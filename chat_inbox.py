"""Opt-in chat inbox. Reads IM only. Never calls the task API or sends messages."""
import collections
import datetime as dt
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import sys
import time
import uuid
from contextlib import closing

sys.path.insert(0, str(Path(__file__).resolve().parent))
import chat_ai
import chat_source
from feishu_import import identity, ImportFailure
from task_codex import executable, Notice

# Only local evidence of relevance. Passing this filter alone never creates a card.
WORK = re.compile(
    r"请|麻烦|辛苦|帮|需要|提交|交付|审核|审阅|核对|评审|回复|确认|补充|反馈|处理|修改|审批|负责|安排|跟进|"
    r"提醒|开会|会议|参会|报名|讨论|过目|看看|看下|看一下|检查|推进|谁来|能否|可否|有空|方便|是否|"
    r"我来|我会|我去|我负责|交给我|发我|给我|截止|到期|之前|明天|今天|周[一二三四五六日]|[0-9]+点|"
    r"延期|取消|改期|风险|告警|阻塞|失败|进展|上线|发布|通知|汇报|复盘|待办|分工|"
    r"提测|测试|排查|协调|安排|交接|转交|过一下|核实|查收|协助|对齐|更新|完成|支持下|"
    r"劳驾|定一下|决定|拍板|答复|提交|跟一下|验收|处理|梳理|补一下|[?？]|"
    r"\b(please|could you|can you|review|assign|follow up|deadline|meeting|i.ll|due|urgent|action required)\b", re.I)
UPDATE = re.compile(r"进度|进展|更新|已|完成|结束|不用|不必|收到|搞定|定了|排期|发了|通过|好了|推迟|提前|"
                    r"改到|取消|撤回|暂停|结果|延后|有变|办妥|修复|\b(done|sent|finished|cancelled|approved|blocked|updated)\b", re.I)
NOISE = re.compile(r"(?:谢谢|多谢|早上好|你好|哈哈+|辛苦了|赞|好的?|嗯+|收到|ok|thanks?|hello)[!！。~～\s]*", re.I)
PREFIX = "飞书跟进 · "
CLOSED = ("已完成", "已忽略")
WINDOW = 2 * 3600
OVERLAP = 10 * 60


class InboxError(Exception):
    """A fixed notice safe for display."""


def get(db, key):
    row = db.execute("SELECT v FROM meta WHERE k=?", (key,)).fetchone()
    return row[0] if row else ""


def put(db, key, value):
    db.execute("INSERT OR REPLACE INTO meta(k,v) VALUES(?,?)", (key, str(value)))


def digest(*args):
    return hashlib.sha256(json.dumps(args, ensure_ascii=False).encode()).hexdigest()


def configure(db, path, mode):
    if mode == "disable":
        # Invalidate in-flight scans, even if the network or Codex is offline.
        with db:
            put(db, "chat_inbox_enabled", 0)
            put(db, "chat_generation", uuid.uuid4().hex)
            put(db, "chat_inbox_error", "")
        return "已停止识别，已有卡片和跟进记录保留在本机。"
    executable()
    # First-use binding is shared with two-way sync, even when it is disabled.
    with path.with_suffix(".feishu_tasks.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        _, binding = identity()
        with db:
            db.execute("BEGIN IMMEDIATE")
            if get(db, "feishu_sync_binding") not in ("", binding):
                raise InboxError("飞书账号或应用与看板不符。请切回原账号，或使用独立的数据目录。")
            db.execute("""CREATE TABLE IF NOT EXISTS chat_seen(
                key TEXT PRIMARY KEY, signature TEXT NOT NULL, task INTEGER,
                thread TEXT NOT NULL, at INTEGER NOT NULL)""")
            db.execute("CREATE INDEX IF NOT EXISTS chat_by_task ON chat_seen(task, at)")
            if get(db, "chat_inbox_enabled") != "1":
                put(db, "chat_after", int(time.time()) - WINDOW)
                put(db, "chat_until", 0)
                put(db, "inbox_stats", "")
            put(db, "feishu_sync_binding", binding)
            put(db, "chat_inbox_enabled", 1)
            put(db, "chat_inbox_auto", int(mode == "enable-auto"))
            put(db, "chat_generation", uuid.uuid4().hex)
            put(db, "chat_inbox_error", "")
    return "已启用飞书聊天识别。"


def check(db, generation):
    if (not generation or get(db, "chat_generation") != generation
            or get(db, "chat_inbox_enabled") != "1"):
        raise InboxError("识别设置已更改，本次检查已停止。")


def account(db, generation):
    check(db, generation)
    owner, binding = identity()
    if binding != get(db, "feishu_sync_binding"):
        raise InboxError("登录身份变化，已暂停聊天识别。请切回绑定的飞书账号和应用。")
    return owner


def filters(db):
    rules = collections.defaultdict(set)
    for kind, value in db.execute("SELECT kind,value FROM inbox_rules WHERE value!=''"):
        rules[kind].add(value)
    muted = rules["mute_chat"]
    # Same feedback thresholds as AppState.autoMutedChats.
    for cid, ignored, accepted in db.execute("""
        SELECT c.chat_id, sum(t.state='已忽略' AND EXISTS
           (SELECT 1 FROM history h WHERE h.task=t.id AND
            (h.note LIKE '桌面更新%已忽略%' OR h.note LIKE '本人忽略%'))),
           sum(t.state IN ('待办','进行中','等回执','已完成'))
        FROM task_origin_context c JOIN tasks t ON t.id=c.task GROUP BY c.chat_id"""):
        if cid not in rules["allow_chat"] and ((ignored >= 2 and not accepted)
                or (ignored >= 3 and ignored >= 3 * accepted)):
            muted.add(cid)
    return muted, {k.casefold() for k in rules["mute_keyword"]}


def eligible(m, rules):
    muted, keywords = rules
    return ((m["chat"] not in muted or m["mentioned"])
            and not any(k in m["text"].casefold() for k in keywords))


def body(title):
    return re.sub(r"^需要(?:处理|回复|看)\s*·\s*", "", title).strip()


def clean(text, names):
    # Screen before truncation. Sender names and thread / account IDs are local only.
    for name in names:
        text = text.replace(name, "〔成员〕")
    return chat_ai.clean(text)


def prepare(rows, rules):
    names = sorted({m.get(field, "") for m in rows for field in ("sender_name", "chat_name")
                    if len(m.get(field, "")) >= 2}, key=len, reverse=True)
    streams = collections.defaultdict(list)
    for m in rows:
        if not eligible(m, rules):
            continue
        text = clean(m["text"], names)
        if not text and not m["deleted"]:
            continue
        if (m["group"] and not m["me"] and not m["mentioned"] and m.get("mentioned_other")
                and not m["parent"] and not m["deleted"]):
            continue
        m["safe"] = text
        m["key"] = digest(m["chat"], m["mid"])
        m["signature"] = digest(text, m["deleted"], m["mentioned"])
        streams[(m["chat"], m["thread"])].append(m)
    return names, streams


def existing(db, chat, thread):
    return db.execute("""
        SELECT t.id, t.title, t.state, t.phase, coalesce(p.due,'') due, max(s.at) latest
        FROM task_origin_context c JOIN tasks t ON t.id=c.task
        JOIN chat_seen s ON s.task=t.id LEFT JOIN desktop_plan p ON p.task=t.id
        WHERE c.chat_id=? AND s.thread=? AND t.phase='' AND t.state NOT IN ('已忽略','已完成')
        GROUP BY t.id ORDER BY latest DESC,t.id DESC""", (chat, thread)).fetchall()


def linked(db, m):
    # A direct parent may open a new thread from an existing top-level message.
    for key in (m["key"], *(digest(m["chat"], x) for x in (m["parent"], m["root"]) if x)):
        row = db.execute("""SELECT t.id,t.state,t.title,coalesce(p.due,'') due,t.phase
            FROM chat_seen s JOIN tasks t ON t.id=s.task
            LEFT JOIN desktop_plan p ON p.task=t.id JOIN task_origin_context c ON t.id=c.task
            WHERE s.key=? AND c.chat_id=?""", (key, m["chat"])).fetchone()
        if row:
            return row
    return None


def pending(db, stream):
    active = bool(existing(db, stream[0]["chat"], stream[0]["thread"]))
    recent = set()
    result = []
    for m in stream:
        seen = db.execute("SELECT signature FROM chat_seen WHERE key=?", (m["key"],)).fetchone()
        if seen and seen[0] == m["signature"]:
            continue
        match = linked(db, m)
        if match and (match["state"] in CLOSED or match["phase"]):
            continue
        if m["deleted"]:
            if match and seen:
                result.append(m)
            continue
        text = m["safe"]
        associated = match or m["parent"] in recent or m["root"] in recent
        if not associated and not m["mentioned"] and NOISE.fullmatch(text):
            continue
        if (associated or m["mentioned"] or WORK.search(text) or
                ((active or recent) and UPDATE.search(text))):
            recent.add(m["mid"])
            result.append(m)
    return result


def inputs(db, stream, batch, names):
    chat, thread = stream[0]["chat"], stream[0]["thread"]
    refs = {m["key"]: linked(db, m) for m in batch}
    tasks = {}
    for row in list(refs.values()) + list(existing(db, chat, thread)):
        if row is None or row["id"] in tasks or row["state"] in CLOSED or row["phase"]:
            continue
        title = clean(body(row["title"]), names)
        if title:
            tasks[row["id"]] = dict(id=len(tasks)+1, title=title[:96], state=row["state"], due=row["due"])
        if len(tasks) == 12:
            break
    # At most two recent, relevant neighbors per candidate, from the same stream.
    keys = {m["key"] for m in batch}
    positions = {m["key"]: i for i, m in enumerate(stream)}
    context = set()
    for m in batch:
        pos = positions[m["key"]]
        for other in stream[max(0, pos-2):pos]:
            if (not other["deleted"] and (other["mid"] in (m["root"], m["parent"])
                    or (WORK.search(other["safe"]) and
                        (dt.datetime.fromisoformat(m["time"]) - dt.datetime.fromisoformat(other["time"])).total_seconds() < 900))):
                context.add(other["key"])
    actors, messages, source = {}, [], {}
    for m in stream:
        key = m["key"]
        if key not in keys and key not in context:
            continue
        me = m["me"]
        actor = "本人" if me else actors.setdefault(m["actor"], "成员%d" % (len(actors)+1))
        ref = refs.get(key)
        reply = tasks.get(ref["id"], {}).get("id", 0) if ref else 0
        i = len(messages)+1
        messages.append(dict(i=i, time=m["time"][:16], actor=actor, me=me, mentioned=m["mentioned"],
                             group=m["group"], text=m["safe"][:320 if key in keys else 160],
                             reply=reply, context=key not in keys))
        if key in keys:
            source[i] = m
    return messages, list(tasks.values()), source, {v["id"]: k for k,v in tasks.items()}


def insert(db, m, decision, auto):
    state = ("待办" if auto and decision["kind"] == "需要处理" and
             decision["confidence"] == "high" else "待确认")
    title = decision["kind"] + " · " + decision["title"]
    tid = db.execute("INSERT INTO tasks(origin,title,source,state) VALUES(?,?,?,?)",
                     ("chat/" + m["key"], title, m["source"], state)).lastrowid
    # Only explicit user actions in Store.swift can enqueue a Feishu write.
    db.execute("INSERT INTO desktop_plan(task,due,priority) VALUES(?,?,0)", (tid, decision["due"]))
    db.execute("""INSERT INTO task_origin_context(task,chat_id,chat_name,chat_type,sender_id,sender_name)
                  VALUES(?,?,?,?,?,?)""",
               (tid, m["chat"], m.get("chat_name") or ("群聊" if m["group"] else "私聊"),
                "group" if m["group"] else "p2p", m["actor"], "本人" if m["me"] else m.get("sender_name", "")))
    db.execute("INSERT INTO history(task,at,note) VALUES(?,?,?)",
               (tid, time.time(), "飞书识别 · " + m["time"][:16] + " · " + state))
    return tid


def progress(db, tid, m, op, summary, due):
    label = {"done": "完成待核实", "cancel": "取消待核实", "progress": "进展", "recall": "消息已撤回"}[op]
    notice = label + (" · " + summary if summary else "")
    if due:
        notice += " · 请核对日期 " + due
    # Changes to title, due, and state always require a user action on the board.
    now = time.time()
    db.execute("INSERT INTO history(task,at,note) VALUES(?,?,?)",
               (tid, now, PREFIX + m["time"][:16] + " · " + notice))
    if not m["me"] or op in ("done", "cancel", "recall"):
        db.execute("""INSERT OR REPLACE INTO task_reply_alerts(task,at,sender,preview,seen)
                      VALUES(?,?,?,?,0)""", (tid, now, "本人" if m["me"] else m.get("sender_name") or "对方", notice))


def apply_batch(db, source, refs, decisions, generation, stats):
    with db:
        db.execute("BEGIN IMMEDIATE")
        check(db, generation)
        rules = filters(db)
        auto = get(db, "chat_inbox_auto") == "1"
        if [d["i"] for d in decisions] != list(source):
            raise InboxError("识别结果不完整，将在下次检查时重试。")
        for d in decisions:
            m = source[d["i"]]
            if not eligible(m, rules):
                continue
            previous = db.execute("SELECT task FROM chat_seen WHERE key=?", (m["key"],)).fetchone()
            tid = previous[0] if previous else None
            op = d["op"]
            link = linked(db, m)
            if link and (link["state"] in CLOSED or link["phase"]):
                continue
            if op == "new":
                same = next((r for r in existing(db, m["chat"], m["thread"])
                             if body(r["title"]).casefold() == d["title"].casefold()), None)
                if tid or same:
                    # Edited source or duplicate request: never overwrite a user's edits.
                    tid = tid or same["id"]
                    op = "progress" if previous or (d["due"] and d["due"] != same["due"]) else "skip"
                else:
                    tid = insert(db, m, d, auto)
                    stats["added"] += 1
                refs[-d["i"]] = tid
            elif op != "skip":
                tid = refs.get(d["task"])
                if not tid or (link and link["id"] != tid):
                    continue
            if op in ("progress", "done", "cancel", "recall"):
                # Revalidate after the model call. A task may have been closed or
                # merged by the user, or updated by task sync, during inference.
                valid = db.execute("""SELECT 1 FROM tasks t JOIN task_origin_context c ON c.task=t.id
                    WHERE t.id=? AND c.chat_id=? AND t.phase='' AND t.state NOT IN ('已忽略','已完成')""",
                                   (tid, m["chat"])).fetchone()
                if not valid:
                    continue
                progress(db, tid, m, op, d["title"], d["due"])
                stats["followed"] += 1
            db.execute("INSERT OR REPLACE INTO chat_seen(key,signature,task,thread,at) VALUES(?,?,?,?,?)",
                       (m["key"], m["signature"], tid, m["thread"], int(time.time())))


def scan(db, generation):
    owner = account(db, generation)
    floor = int(get(db, "chat_after"))
    last = int(get(db, "chat_until"))
    now = int(time.time())
    if last > now:
        raise InboxError("本机时间早于上次检查，请核对系统时间。")
    start = max(floor, last - OVERLAP)
    end = min(now, (last or floor) + WINDOW)
    rows = chat_source.fetch(dt.datetime.fromtimestamp(start).astimezone(),
                             dt.datetime.fromtimestamp(end).astimezone(), owner)
    account(db, generation)
    rules = filters(db)
    names, streams = prepare(rows, rules)
    stats = dict(until=dt.datetime.fromtimestamp(end).astimezone().isoformat(), messages=len(rows),
                 chats=len({m["chat"] for m in rows}), analyzed=0, added=0, followed=0,
                 muted_chats=len(rules[0]))
    # One conversation / topic per call. Checkpoint finished batches by message
    # fingerprint so retrying a later failure cannot duplicate earlier cards.
    for stream in streams.values():
        todo = pending(db, stream)
        while todo:
            check(db, generation)
            batch = todo[:18]
            del todo[:18]
            recalls = [m for m in batch if m["deleted"]]
            for m in recalls:
                row = linked(db, m)
                if row:
                    apply_batch(db, {1:m}, {1:row["id"]},
                                [dict(i=1, op="recall", task=1, title="", due="")], generation, stats)
            current = [m for m in batch if not m["deleted"]]
            if not current:
                continue
            # If a mute rule changed, refetch on the next check instead of
            # sending even a context excerpt from a newly muted conversation.
            if filters(db) != rules:
                raise InboxError("屏蔽规则已改变，下次按新规则检查。")
            messages, tasks, source, refs = inputs(db, stream, current, names)
            account(db, generation)
            decisions = chat_ai.classify(messages, tasks)
            account(db, generation)
            apply_batch(db, source, refs, decisions, generation, stats)
            stats["analyzed"] += len(current)
    account(db, generation)
    with db:
        db.execute("BEGIN IMMEDIATE")
        check(db, generation)
        put(db, "chat_until", end)
        put(db, "inbox_stats", json.dumps(stats))
        put(db, "chat_inbox_error", "")
        db.execute("DELETE FROM chat_seen WHERE task IS NULL AND at<?", (end - 7 * 86400,))
    msg = "检查 {chats} 个会话，新增 {added} 项，跟进 {followed} 项。".format(**stats)
    if end < now:
        msg += "上次离线较久，后续将继续补查。"
    return dict(message=msg, stats=stats)


def run(mode):
    if mode not in ("enable", "enable-auto", "disable", "scan"):
        raise InboxError("无法识别的聊天检查命令。")
    root = Path(os.environ.get("WORKBOARD_HOME") or Path.home() / "Library/Application Support/WorkBoard")
    path = root / "tasks.sqlite"
    if not path.is_absolute() or path.is_symlink() or not path.is_file():
        raise InboxError("请先打开 WorkBoard 初始化本机任务库。")
    with closing(sqlite3.connect(path.as_uri() + "?mode=rw", uri=True, timeout=5)) as db:
        db.row_factory = sqlite3.Row
        if db.execute("PRAGMA user_version").fetchone()[0] != 1:
            raise InboxError("本机任务库版本不兼容。")
        if mode != "scan":
            return dict(message=configure(db, path, mode))
        with path.with_suffix(".chat.lock").open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise InboxError("另一轮聊天检查正在进行。")
            generation = get(db, "chat_generation")
            check(db, generation)
            try:
                return scan(db, generation)
            except Exception as exc:
                error = str(exc) if isinstance(exc, SAFE) else "本轮聊天检查未完成，将从上次成功时间补查。"
                with db:
                    db.execute("BEGIN IMMEDIATE")
                    if get(db, "chat_generation") == generation:
                        put(db, "chat_inbox_error", error)
                raise InboxError(error) from None


SAFE = (InboxError, chat_ai.ChatAIError, chat_source.ChatSourceError, Notice, ImportFailure)


def main(args):
    os.umask(0o077)
    try:
        print(json.dumps(run(args[0] if len(args) == 1 else ""), ensure_ascii=False))
        return 0
    except SAFE as exc:
        message = str(exc)
    except Exception:
        message = "无法检查聊天，请核对本机任务库、飞书和 Codex CLI 登录。"
    print(json.dumps(dict(error=message), ensure_ascii=False))
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
