"""Read the signed-in user's Feishu conversations. No raw messages on disk."""
import datetime as dt
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parent))
from feishu_import import cli, ImportFailure

PAGE_SIZE, PAGE_LIMIT = 50, 40


class ChatSourceError(Exception):
    """Safe display messages only. CLI diagnostics may include private data."""


def _search(program, left, right, timeout):
    args = [program, "im", "+messages-search", "--as", "user", "--format", "json",
            "--start", dt.datetime.fromtimestamp(left).astimezone().isoformat(),
            "--end", dt.datetime.fromtimestamp(right).astimezone().isoformat(),
            "--sender-type", "user", "--page-all", "--page-size", str(PAGE_SIZE),
            "--page-limit", str(PAGE_LIMIT), "--no-reactions"]
    proc = subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout,
                          env=dict(os.environ, LARKSUITE_CLI_NO_UPDATE_NOTIFIER="1",
                                   LARKSUITE_CLI_NO_SKILLS_NOTIFIER="1"))
    if proc.returncode:
        raise ChatSourceError("飞书消息读取失败，请检查 lark-cli 用户登录、消息搜索与读取权限及网络。")
    response = json.loads(proc.stdout)
    if response.get("ok") is not True or response.get("identity") != "user" or response.get("dry_run"):
        raise ChatSourceError("飞书未以本人身份返回有效的消息，请重新检查登录。")
    data = response["data"]
    rows = data["messages"]
    if not isinstance(rows, list) or type(data["has_more"]) is not bool:
        raise ValueError
    for part in (response, response.get("meta") or {}, data):
        pager = part.get("pagination") or {}
        if (part.get("has_more") or part.get("page_token") or part.get("partial")
                or part.get("truncated") or part.get("truncations")
                or pager.get("complete") is False or pager.get("has_more")):
            return None
    if len(rows) >= PAGE_SIZE * PAGE_LIMIT or int(data.get("total") or 0) > len(rows):
        return None
    return rows


def _clock(value):
    if re.fullmatch(r"\d{10}|\d{13}", str(value)):
        return int(value) / (1000 if len(str(value)) == 13 else 1)
    # The CLI formats local time without an offset on some versions.
    return dt.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()


def _id(value, prefix=""):
    if not isinstance(value, str) or not re.fullmatch(prefix + r"[\w-]{1,160}", value, re.ASCII):
        raise ValueError
    return value


def _position(value):
    return int(value) if re.fullmatch(r"\d{1,20}", str(value), re.ASCII) else -1


def _source(row, chat, thread):
    # Reconstruct the URL from IDs and numeric offsets only. Never persist a CLI
    # link verbatim or use any URL found in the message body.
    base = "https://applink.feishu.cn/client/"
    if thread:
        url = base + "thread/open?open_chat_id=" + chat + "&open_thread_id=" + thread
        key, field = "thread_position", "thread_message_position"
    else:
        url = base + "chat/open?openChatId=" + chat
        key, field = "position", "message_position"
    position = _position(row.get(field))
    if position == -1:
        try:
            link = urlsplit(row.get("message_app_link") or "")
            query = parse_qs(link.query, max_num_fields=8)
            if (link.scheme == "https" and link.netloc == "applink.feishu.cn"
                    and query.get("open_chat_id", query.get("openChatId")) == [chat]
                    and (not thread or query.get("open_thread_id") == [thread])):
                position = _position(query.get(key, [""])[0])
        except (TypeError, ValueError, AttributeError):
            pass
    return url if position == -1 else url + "&" + key + "=" + str(position)


def _name(value):
    return " ".join((value or "").replace("\0", "").split())[:80]


def _message(row, owner, stamp):
    sender = row.get("sender") or {}
    partner = row.get("chat_partner") or {}
    actor = sender.get("id") or sender.get("open_id") or ""
    deleted = bool(row.get("deleted") or row.get("recalled"))
    if (sender.get("sender_type", "user") != "user" or sender.get("is_agent")
            or actor.startswith("cli_") or row.get("msg_type") in ("system", "sticker", "reaction")):
        return None
    if row.get("chat_type") == "p2p" and (partner.get("is_agent") or partner.get("is_bot")
            or (partner.get("open_id") or partner.get("id") or "").startswith("cli_")):
        return None
    if row.get("chat_type") not in ("group", "p2p") or (not actor and not deleted):
        raise ValueError
    chat = _id(row["chat_id"], "oc_")
    thread = _id(row["thread_id"], "omt_") if row.get("thread_id") else ""
    text = "" if deleted else row.get("content") or ""
    mentioned = other = False
    substitutions = {}
    for mention in row.get("mentions") or []:
        mine = (mention.get("id") or mention.get("open_id")) == owner
        mentioned |= mine
        other |= not mine
        for value in (mention.get("key"), "@" + (mention.get("name") or "")):
            if value and value.startswith("@") and len(value) > 1:
                substitutions[value] = "〔提及本人〕" if mine else "〔提及其他成员〕"
    # Replace longer keys first so that @_user_1 cannot consume @_user_10.
    for value in sorted(substitutions, key=len, reverse=True):
        text = text.replace(value, substitutions[value] + " ")
    text = re.sub(r"!\[[^\]]*\]\([^)]*\)", " ", text)
    text = " ".join(text.replace("\0", " ").split())
    if not text and not deleted:
        return None
    return dict(mid=row["message_id"], chat=chat, thread=thread,
                parent=_id(row["parent_id"], "om_") if row.get("parent_id") else "",
                root=_id(row["root_id"], "om_") if row.get("root_id") else "",
                actor=_id(actor) if actor else "", me=actor == owner, mentioned=mentioned,
                mentioned_other=other, deleted=deleted,
                group=row["chat_type"] == "group", text=text,
                chat_name=_name(row.get("chat_name") or partner.get("name")),
                sender_name=_name(sender.get("name")),
                time=dt.datetime.fromtimestamp(stamp).strftime("%Y-%m-%d %H:%M:%S"),
                source=_source(row, chat, thread))


def fetch(start, end, owner):
    """Return complete, ordered search hits including thread replies, or fail the window."""
    if (not owner or not isinstance(start, dt.datetime) or not isinstance(end, dt.datetime)
            or start.utcoffset() is None or end.utcoffset() is None or start.timestamp() >= end.timestamp()):
        raise ChatSourceError("请确认飞书账号和带时区的消息检索时间范围。")
    try:
        program = cli()
        deadline = time.monotonic() + 90
        windows = [(math.floor(start.timestamp()), math.ceil(end.timestamp()))]
        found = {}
        while windows:
            left, right = windows.pop()
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise ChatSourceError("飞书消息读取超时，未保存不完整的结果。")
            rows = _search(program, left, right, min(45, remaining))
            if rows is None:
                if right - left <= 1:
                    raise ChatSourceError("飞书消息分页未完整返回，已保留上次进度。")
                middle = (left + right) // 2
                windows.extend([(middle, right), (left, middle)])
                continue
            for row in rows:
                key = _id(row["message_id"], "om_")
                stamp = _clock(row["create_time"])
                msg = _message(row, owner, stamp)
                if msg is None:
                    continue
                # Overlapping pages may contain several edits or a recall.
                version = (msg["deleted"], _clock(row.get("update_time") or row["create_time"]))
                order = (stamp, _position(row.get("message_position")),
                         _position(row.get("thread_message_position")), key)
                if key not in found or version >= found[key][0]:
                    found[key] = (version, order, msg)
        return [entry[2] for entry in sorted(found.values(), key=lambda entry: entry[1])]
    except ImportFailure:
        raise ChatSourceError("未找到 lark-cli，请安装飞书 CLI 并登录本人账号。") from None
    except subprocess.TimeoutExpired:
        raise ChatSourceError("飞书消息读取超时，请稍后重试。") from None
    except (KeyError, TypeError, ValueError, AttributeError, OverflowError, OSError,
            RecursionError, subprocess.SubprocessError):
        raise ChatSourceError("飞书消息不完整或格式异常，已保留上次进度。") from None
