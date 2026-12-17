"""Manual import only. Reads the signed-in user's tasks or primary calendar."""
import datetime as dt
import hashlib
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import time
from contextlib import closing
from pathlib import Path
from zoneinfo import ZoneInfo


class ImportFailure(Exception):
    """Only fixed, safe messages may be displayed by the app."""


def cli():
    path = os.environ.get("WORKBOARD_LARK")
    if path:
        found = path if os.path.isabs(path) and shutil.which(path) else None
    else:
        dirs = [d for d in os.get_exec_path() if os.path.isabs(d)]
        dirs.extend(["/opt/homebrew/bin", "/usr/local/bin", str(Path.home() / ".local/bin")])
        found = shutil.which("lark-cli", path=os.pathsep.join(dirs))
    if not found:
        raise ImportFailure("未找到 lark-cli，请先安装并登录。")
    return found


def identity():
    proc = subprocess.run([cli(), "auth", "status", "--json"], stdin=subprocess.DEVNULL,
                          capture_output=True, timeout=12,
                          env=dict(os.environ, LARKSUITE_CLI_NO_UPDATE_NOTIFIER="1",
                                   LARKSUITE_CLI_NO_SKILLS_NOTIFIER="1"))
    if proc.returncode:
        raise ImportFailure("请先用 lark-cli 登录本人账号。")
    data = json.loads(proc.stdout)
    user = data.get("identities", {}).get("user", {})
    owner, app = user.get("openId"), data.get("appId")
    if not owner or not app or user.get("status") not in (None, "ready"):
        raise ImportFailure("请先用 lark-cli 登录本人账号。")
    return owner, hashlib.sha256(json.dumps([app, owner]).encode()).hexdigest()


def read_rows(kind, start, end):
    if kind == "tasks":
        args = ["task", "+get-my-tasks", "--complete=false", "--page-all"]
        key = "tasks"
    else:
        args = ["calendar", "+agenda", "--calendar-id", "primary",
                "--start", start.isoformat(), "--end", end.isoformat()]
        key = "events"
    env = dict(os.environ, LARKSUITE_CLI_NO_UPDATE_NOTIFIER="1", LARKSUITE_CLI_NO_SKILLS_NOTIFIER="1")
    proc = subprocess.run([cli(), *args, "--as", "user", "--format", "json"], env=env,
                          stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, timeout=45)
    if proc.returncode:
        raise ImportFailure("飞书读取失败，请检查 lark-cli 用户登录、授权和网络。")
    result = json.loads(proc.stdout)
    if result.get("ok") is not True or result.get("identity", "user") != "user":
        raise ImportFailure("无法以本人身份读取飞书，请检查登录和权限。")
    data = result["data"]
    for part in (result, result.get("meta"), data):
        if isinstance(part, dict) and any(part.get(k) for k in ("has_more", "page_token", "truncated")):
            raise ImportFailure("飞书仅返回了部分数据，已保留原有记录。")
    rows = data.get(key, data.get("items")) if isinstance(data, dict) else data
    if not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows):
        raise ValueError
    return rows


def timestamp(value):
    value_zone = None
    if isinstance(value, dict):
        value_zone = value.get("timezone")
        value = value.get("timestamp") or value.get("date") or value.get("date_time") or value.get("datetime")
    if str(value).isdigit():
        return int(value) // (1000 if len(str(value)) == 13 else 1)
    point = dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
    if value_zone and point.tzinfo is None and len(value) > 10:
        point = point.replace(tzinfo=ZoneInfo(value_zone))
    return int(point.timestamp())


def title(row):
    text = row.get("summary") or row.get("title") or ""
    return " ".join(text.replace("\0", " ").split())


def meetings(rows, start, end):
    result = []
    for row in rows:
        rsvp = row.get("self_rsvp_status") or row.get("self_attendee_status")
        if (row.get("status") in ("cancelled", "canceled") or row.get("free_busy_status") == "free"
                or rsvp in ("decline", "declined", "reject")):
            continue
        begin = timestamp(row.get("start_time") or row.get("start"))
        finish = timestamp(row.get("end_time") or row.get("end"))
        if finish <= begin:
            raise ValueError
        if finish <= start.timestamp() or begin >= end.timestamp():
            continue
        name = "忙碌" if row.get("visibility") == "private" else title(row)[:100] or "日历占用"
        result.append({"title": name, "start": begin, "end": finish})
    return sorted(result, key=lambda m: (m["start"], m["end"], m["title"]))


def insert_tasks(db, rows, now):
    count = 0
    linked = {r[0] for r in db.execute("SELECT guid FROM feishu_links")} if db.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='feishu_links'").fetchone() else set()
    for row in rows:
        if (row.get("completed_at") not in (None, "", 0, "0")
                or row.get("completed") is True or row.get("complete") is True
                or row.get("status") in ("completed", "done")):
            continue
        guid = row.get("guid") or row.get("task_guid") or row.get("id")
        name = title(row)
        if not name or not isinstance(guid, str) or not re.fullmatch(r"[\w-]{1,128}", guid, re.ASCII):
            raise ValueError
        if guid.lower() in linked:
            continue
        link = "https://applink.feishu.cn/client/todo/detail?guid=" + guid
        inserted = db.execute("""INSERT INTO tasks(origin,title,source,state)
                                 VALUES(?,?,?,'待确认') ON CONFLICT(origin) DO NOTHING""",
                              ("feishu/task/" + guid, name, link))
        if not inserted.rowcount:
            continue
        task = inserted.lastrowid
        db.execute("INSERT INTO history(task,at,note) VALUES(?,?,'从飞书导入 · 待确认')", (task, now))
        due = row.get("due")
        if isinstance(due, dict) and due.get("timestamp") in ("0", 0):
            due = None
        if due and due != "0":
            day = (dt.datetime.fromtimestamp(timestamp(due), dt.timezone.utc).date()
                   if isinstance(due,dict) and due.get("is_all_day") else dt.date.fromtimestamp(timestamp(due))).isoformat()
            db.execute("INSERT INTO desktop_plan(task,due,priority) VALUES(?,?,0)", (task, day))
        count += 1
    return count


def run(kind):
    directory = Path(os.environ.get("WORKBOARD_HOME") or Path.home() / "Library/Application Support/WorkBoard")
    path = directory / "tasks.sqlite"
    if not path.is_absolute() or not path.is_file():
        raise ImportFailure("请先打开工作看板初始化任务库，并检查存放目录。")
    today = dt.datetime.combine(dt.date.today(), dt.time())
    start = today.astimezone()
    end = (today + dt.timedelta(days=7)).astimezone()
    with closing(sqlite3.connect(path.as_uri() + "?mode=rw", uri=True, timeout=3)) as db:
        if db.execute("PRAGMA user_version").fetchone()[0] != 1:
            raise ImportFailure("工作看板任务库版本不匹配。")
        settings = dict(db.execute("SELECT k,v FROM meta WHERE k LIKE 'feishu_sync_%'"))
        if kind == "tasks" and settings.get("feishu_sync_enabled") == "1":
            raise ImportFailure("已启用双向同步，请使用立即同步。")
        binding = settings.get("feishu_sync_binding")
        if binding and identity()[1] != binding:
            raise ImportFailure("请切回本机任务库绑定的飞书账号。")
        rows = read_rows(kind, start, end)
        if binding and identity()[1] != binding:
            raise ImportFailure("账号已变化，导入已取消。")
        now = int(time.time())
        with db:
            if kind == "tasks":
                count = insert_tasks(db, rows, now)
                key, value = "tasks_imported_at", str(now)
            else:
                events = meetings(rows, start, end)
                count = len(events)
                key, value = "calendar_snapshot", json.dumps({"updated": now, "meetings": events})
            db.execute("INSERT OR REPLACE INTO meta(k,v) VALUES(?,?)", (key, value))
    return count


def main(args):
    try:
        if args not in (["tasks"], ["calendar"]):
            raise ImportFailure("请指定 tasks 或 calendar。")
        print(json.dumps({"count": run(args[0])}))
        return 0
    except ImportFailure as exc:
        error = str(exc)
    except subprocess.TimeoutExpired:
        error = "飞书读取超时，请稍后重试。"
    except sqlite3.Error:
        error = "本地任务库不可用，请检查目录权限或稍后重试。"
    except OSError:
        error = "请检查 lark-cli 安装位置和访问权限。"
    except Exception:
        error = "飞书数据格式异常，已保留原有记录。"
    print(json.dumps({"error": error}, ensure_ascii=False))
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
