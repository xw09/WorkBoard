"""Offline regression tests. No account, command-line client or network required."""
import datetime as dt
import io
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import feishu_import as importer


class ImportTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="work board ")
        self.addCleanup(temp.cleanup)
        self.db = sqlite3.connect(Path(temp.name) / "tasks.sqlite")
        self.addCleanup(self.db.close)
        self.db.executescript("""
            PRAGMA user_version = 1;
            CREATE TABLE tasks(id INTEGER PRIMARY KEY, origin TEXT UNIQUE, title TEXT, source TEXT, state TEXT);
            CREATE TABLE history(task INTEGER, at REAL, note TEXT);
            CREATE TABLE desktop_plan(task INTEGER PRIMARY KEY, due TEXT, priority INTEGER);
            CREATE TABLE meta(k TEXT PRIMARY KEY, v TEXT);
        """)
        changes = [patch.dict(os.environ, WORKBOARD_HOME=temp.name),
                   patch.object(importer, "cli", return_value="/mock/lark-cli"),
                   patch.object(subprocess, "run")]
        for change in changes:
            self.client = change.start()
            self.addCleanup(change.stop)

    def execute(self, mode, payload=None, fail=False, **fields):
        result = dict(ok=True, identity="user", data=payload)
        result.update(fields)
        self.client.return_value = subprocess.CompletedProcess([], 0, json.dumps(result).encode())
        out = io.StringIO()
        with redirect_stdout(out):
            code = importer.main([mode])
        self.assertEqual(code, int(fail), out.getvalue())
        answer = json.loads(out.getvalue())
        self.assertEqual(set(answer), {"error" if fail else "count"})
        self.assertNotIn("DO_NOT_ECHO", out.getvalue())
        return next(iter(answer.values()))

    def test_tasks(self):
        today = dt.date.today()
        due = str(int(dt.datetime.combine(today, dt.time(10)).timestamp()) * 1000)
        task = {"guid": "a1", "summary": "报告", "due": {"timestamp": due},
                "url": "file:///DO_NOT_ECHO", "description": "DO_NOT_ECHO"}
        rows = [task, task, {"task_guid": "b2", "title": "报告", "due": {"timestamp": "0"}},
                dict(task, guid="c3", completed_at="100")]
        self.assertEqual(self.execute("tasks", {"items": rows}), 2)
        self.assertEqual(self.client.call_args.args[0][1:],
                         ["task", "+get-my-tasks", "--complete=false", "--page-all",
                          "--as", "user", "--format", "json"])
        self.assertEqual(self.db.execute("SELECT due FROM desktop_plan").fetchall(), [(today.isoformat(),)])
        self.assertEqual(self.db.execute("SELECT count(*) FROM tasks WHERE state='待确认'").fetchone()[0], 2)
        self.assertNotIn("DO_NOT_ECHO", str(self.db.execute("SELECT * FROM tasks").fetchall()))
        with self.db:
            self.db.execute("UPDATE tasks SET title='本地修改',state='已忽略'")
        self.assertEqual(self.execute("tasks", {"tasks": rows}), 0)
        self.assertEqual(self.db.execute("SELECT DISTINCT title,state FROM tasks").fetchall(), [("本地修改", "已忽略")])
        self.assertEqual(self.db.execute("SELECT count(*) FROM history").fetchone()[0], 2)

    def test_calendar(self):
        today = dt.datetime.combine(dt.date.today(), dt.time(9)).astimezone()
        start = int(today.timestamp())
        event = {"summary": "计划", "start_time": {"datetime": today.isoformat()},
                 "end_time": {"timestamp": str(start + 3600)}, "description": "DO_NOT_ECHO"}
        events = [event, dict(event, title="DO_NOT_ECHO", visibility="private"),
                  dict(event, status="cancelled"), dict(event, free_busy_status="free"),
                  dict(event, self_attendee_status="declined"),
                  {"start": start - 10 * 86400, "end": start - 9 * 86400}]
        self.assertEqual(self.execute("calendar", {"events": events}), 2)
        args = self.client.call_args.args[0]
        self.assertEqual(args[1:5], ["calendar", "+agenda", "--calendar-id", "primary"])
        self.assertEqual(args[-4:], ["--as", "user", "--format", "json"])
        dates = [dt.datetime.fromisoformat(args[args.index(flag) + 1]).date() for flag in ("--start", "--end")]
        self.assertEqual(dates, [today.date(), today.date() + dt.timedelta(days=7)])
        query = "SELECT v FROM meta WHERE k='calendar_snapshot'"
        data = self.db.execute(query).fetchone()[0]
        self.assertNotIn("DO_NOT_ECHO", data)
        self.assertEqual(json.loads(data)["meetings"], [
            {"title": title, "start": start, "end": start + 3600} for title in ("忙碌", "计划")])
        self.execute("calendar", {"events": [], "has_more": True}, fail=True)
        self.execute("calendar", [], identity="bot", fail=True)
        self.execute("calendar", [{"start": 1, "end": 0}], fail=True)
        self.assertEqual(self.db.execute(query).fetchone()[0], data)
        self.assertEqual(self.execute("calendar", []), 0)
        self.assertEqual(json.loads(self.db.execute(query).fetchone()[0])["meetings"], [])

    def test_rollback_and_errors(self):
        self.execute("tasks", [{"guid": "x", "title": "有效"}, {"guid": "DO_NOT_ECHO"}], fail=True)
        for table in ("tasks", "history", "meta"):
            self.assertEqual(self.db.execute("SELECT * FROM " + table).fetchall(), [])
        self.execute("unexpected", fail=True)
        self.client.assert_called_once()
        self.client.side_effect = subprocess.TimeoutExpired("DO_NOT_ECHO", 1)
        self.execute("calendar", fail=True)
        self.client.side_effect = [subprocess.CompletedProcess([], 1, b"DO_NOT_ECHO", b"DO_NOT_ECHO")]
        self.execute("tasks", fail=True)


if __name__ == "__main__":
    unittest.main()
