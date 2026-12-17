"""Offline bridge tests. No Codex installation or personal board required."""

import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


BRIDGE = Path(__file__).with_name("task_codex.py")
FAKE = r'''#!/usr/bin/python3 -I
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
assert args[0] == "exec" and args[-1] == "-"
assert "--ephemeral" in args and "--ignore-user-config" in args
assert args[args.index("--sandbox") + 1] == "read-only"
assert 'web_search="disabled"' in args and "shell_tool" in args
root = Path(os.environ["WORKBOARD_HOME"])
with (root / "requests").open("a") as f:
    f.write(json.dumps(sys.stdin.read()) + "\n")
if (root / "fail").exists():
    sys.exit(1)
Path(args[args.index("-o") + 1]).write_text((root / "reply").read_text())
'''


class TaskCodexTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory(prefix="workboard-test-")
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.cli = self.root / "fake-codex"
        self.cli.write_text(FAKE)
        self.cli.chmod(0o700)
        self.log = self.root / "requests"
        self.reply = self.root / "reply"
        self.reply.write_text(json.dumps({"analysis": "需梳理进展", "action": "起草周报"}))
        db = sqlite3.connect(self.root / "tasks.sqlite")
        self.addCleanup(db.close)
        self.db = db
        db.executescript("""
            CREATE TABLE tasks(id PRIMARY KEY, title, state, phase, source);
            CREATE TABLE history(id PRIMARY KEY, task, note);
            CREATE TABLE desktop_plan(task PRIMARY KEY, due);
            INSERT INTO tasks VALUES (1, '周报 user@example.org', '待办', '', 'private-source');
            INSERT INTO history VALUES (2, 1, 'private-history');
            INSERT INTO desktop_plan VALUES (1, '2030-01-01');
        """)
        self.revision = ""

    def request(self, op, text="", approval="", error=None):
        query = dict(id=1, version=2, op=op, text=text, revision=self.revision, approval=approval)
        env = dict(os.environ, WORKBOARD_HOME=str(self.root), WORKBOARD_CODEX=str(self.cli))
        response = subprocess.run(
            [sys.executable, "-I", "-B", str(BRIDGE)], input=json.dumps(query),
            capture_output=True, text=True, timeout=10, env=env, check=True,
        )
        data = json.loads(response.stdout)
        if error:
            self.assertIn(error, data.get("error", ""), data)
        else:
            self.assertNotIn("error", data)
        self.revision = data.get("revision", self.revision)
        return data

    def approve(self, op, text=""):
        preview = self.request(op, text)
        result = self.request(op, text, preview["approval"])
        last_prompt = json.loads(self.log.read_text().splitlines()[-1])
        self.assertTrue(last_prompt.endswith(preview["preview"]))
        return result

    def test_explicit_consent_and_minimal_context(self):
        self.assertEqual(self.request("peek")["status"], "idle")
        preview = self.request("load")
        self.assertEqual(set(json.loads(preview["preview"])), {"任务", "状态", "截止日"})
        self.request("load", approval="invalid", error="重新确认")
        self.assertFalse(self.log.exists())
        self.assertEqual(self.approve("load")["status"], "ready")
        self.assertEqual(self.request("peek")["action"], "起草周报")
        self.assertEqual(self.request("reject")["status"], "rejected")
        self.request("accept", error="重拟")
        self.request("edit", "起草周报", error="已拒绝")
        self.assertEqual(len(self.log.read_text().splitlines()), 1)
        self.approve("revise", "保留重点")
        revised = self.request("edit", "起草简报")
        self.request("edit", "替换文字", revised["approval"], "重新确认")
        self.reply.write_text("本周摘要")
        result = self.approve("edit", "起草简报")
        self.assertEqual(result["status"], "done")
        self.assertEqual(Path(result["file"]).parent, self.root / "Drafts")
        self.assertIn("本周摘要", Path(result["file"]).read_text())
        for private in ("private-source", "private-history", "user@example.org"):
            self.assertNotIn(private, self.log.read_text())
        self.assertEqual(len(self.log.read_text().splitlines()), 3)
        self.request("accept", error="重拟")
        self.assertEqual(self.db.execute("SELECT state FROM tasks").fetchone()[0], "待办")

    def test_stale_or_sensitive_input(self):
        pending = self.request("load")
        self.db.execute("UPDATE tasks SET title='新标题'")
        self.db.commit()
        self.request("load", approval=pending["approval"], error="重新确认")
        self.db.execute("UPDATE tasks SET title=?", ("密码" + "=" + "示例",))
        self.db.commit()
        self.request("load", error="凭据")
        self.db.execute("INSERT INTO history VALUES (3, 1, '更新')")
        self.db.commit()
        self.request("load", error="任务已更新")
        self.assertFalse(self.log.exists())

    def test_failure_preserves_original_and_allows_retry(self):
        original = self.approve("load")
        (self.root / "fail").touch()
        confirm = self.request("accept")
        self.request("accept", approval=confirm["approval"], error="登录")
        self.assertEqual(self.request("peek"), original)
        (self.root / "fail").unlink()
        self.reply.write_text("本周草稿")
        self.assertEqual(self.approve("accept")["result"], "本周草稿")
        self.cli.unlink()
        self.request("load", error="未找到 Codex CLI")
        self.assertEqual(self.request("peek")["status"], "done")


if __name__ == "__main__":
    unittest.main()
