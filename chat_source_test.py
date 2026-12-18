"""Offline account-wide message search tests. No account or network is used."""
import datetime as dt
import json
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import chat_source as source

START = dt.datetime(2026, 4, 10, 10).astimezone()
END = START + dt.timedelta(minutes=30)
OWNER = "ou_owner"


def message(mid, **changes):
    row = dict(message_id=mid, chat_id="oc_room", chat_type="group", chat_name="协作组",
               sender=dict(id="ou_peer", name="同事", sender_type="user"),
               create_time="2026-04-10 10:15", content="请核对报告", msg_type="text")
    row.update(changes)
    return row


def response(*messages, more=False, meta=None, **options):
    data = dict(messages=messages, has_more=more, **options)
    return subprocess.CompletedProcess([], 0, json.dumps(dict(ok=True, identity="user", data=data, meta=meta)))


class ChatSourceTests(unittest.TestCase):
    def setUp(self):
        for p in [patch.object(source, "cli", return_value="/example/lark-cli"),
                  patch.object(source.subprocess, "run")]:
            self.run_cli = p.start()
            self.addCleanup(p.stop)

    def test_reads_all_chats_as_user_and_preserves_thread_reply(self):
        self.run_cli.return_value = response(
            message("om_follow", message_position="10", thread_id="omt_discuss",
                    thread_message_position=3, parent_id="om_start", root_id="om_topic",
                    mentions=[dict(name="测试用户", key="@_user_1", id=OWNER)],
                    content="@_user_1 请确认 ![Image](placeholder)"),
            message("om_start", chat_type="p2p", chat_name="", chat_partner={"name": "同事"},
                    sender={"id": OWNER, "sender_type": "user"}, message_position=2,
                    mentions=[dict(name="同事", id="ou_peer")], content="@同事\n明天交付吗？"))
        start, follow = source.fetch(START, END, OWNER)
        cmd = self.run_cli.call_args.args[0]
        self.assertEqual(cmd[1:5], ["im", "+messages-search", "--as", "user"])
        self.assertIn("--page-all", cmd)
        self.assertIn("--no-reactions", cmd)
        for flag in ("--is-at-me", "--query", "--chat-id", "--sender", "--output"):
            self.assertNotIn(flag, cmd)
        self.assertTrue(start["me"])
        self.assertFalse(start["group"] or start["mentioned"])
        self.assertEqual(start["chat_name"], "同事")
        self.assertNotIn("同事", start["text"])
        self.assertTrue(start["mentioned_other"])
        self.assertTrue(start["source"].endswith("openChatId=oc_room&position=2"))
        self.assertTrue(follow["group"] and follow["mentioned"])
        self.assertEqual(follow["sender_name"], "同事")
        self.assertEqual(follow["parent"], start["mid"])
        self.assertEqual(follow["root"], "om_topic")
        self.assertEqual(follow["text"], "〔提及本人〕 请确认")
        self.assertEqual(follow["time"], "2026-04-10 10:15:00")
        self.assertIn("open_thread_id=omt_discuss&thread_position=3", follow["source"])

    def test_filters_bots_and_non_text(self):
        self.run_cli.return_value = response(
            message("om_bot", sender={"id": "cli_robot", "sender_type": "app"}),
            message("om_agent", sender={"id": "ou_agent", "is_agent": True}),
            message("om_bot_dm", sender={"id": OWNER}, chat_type="p2p", chat_partner={"is_bot": True}),
            message("om_sticker", msg_type="sticker"),
            message("om_image", content="![Image](img_example)"),
            message("om_announcement", msg_type="post", content="今天下午开会"))
        rows = source.fetch(START, END, OWNER)
        self.assertEqual([x["mid"] for x in rows], ["om_announcement"])

    def test_incomplete_pages_are_retried_as_contiguous_windows(self):
        old = message("om_edit")
        self.run_cli.side_effect = [
            response(message("om_partial"), more=True),
            response(meta={"pagination": {"complete": False}}),
            response(old, message("om_recall")),
            response(message("om_edit", content="改到周三", update_time="2026-04-10 10:20"),
                     message("om_recall", deleted=True, content="原文不可见")),
            response(old, message("om_recall"))]
        rows = source.fetch(START, END, OWNER)
        self.assertEqual([r["mid"] for r in rows], ["om_edit", "om_recall"])
        self.assertEqual(rows[0]["text"], "改到周三")
        self.assertTrue(rows[1]["deleted"])
        self.assertEqual(rows[1]["text"], "")
        commands = [call.args[0] for call in self.run_cli.call_args_list]
        self.assertEqual(len(commands), 5)
        for left, right in zip(commands[2:], commands[3:]):
            self.assertEqual(left[left.index("--end") + 1], right[right.index("--start") + 1])

    def test_incomplete_smallest_window_never_succeeds(self):
        for response_data in (response(more=True), response(total=1), response(truncations=["body"]),
                              response(page_token="partial"), response(meta={"pagination": {"has_more": True}}),
                              response(meta={"truncated": True})):
            self.run_cli.return_value = response_data
            with self.assertRaises(source.ChatSourceError):
                source.fetch(START, START + dt.timedelta(seconds=1), OWNER)

    def test_rebuilds_links_and_localizes_timestamps(self):
        self.run_cli.return_value = response(
            message("om_one", create_time=str(int(START.timestamp()*1000)),
                    message_app_link="https://applink.feishu.cn/client/chat/open?openChatId=oc_room&position=12&extra=private"),
            message("om_two", create_time=END.astimezone(dt.timezone.utc).isoformat(),
                    message_app_link="https://example.org/?openChatId=oc_room&position=1"))
        first, second = source.fetch(START, END, OWNER)
        base = "https://applink.feishu.cn/client/chat/open?openChatId=oc_room"
        self.assertEqual(first["source"], base + "&position=12")
        self.assertEqual(second["source"], base)
        self.assertEqual(first["time"], "2026-04-10 10:00:00")
        self.assertEqual(second["time"], "2026-04-10 10:30:00")

    def test_response_errors_never_echo_private_data(self):
        for bad in (subprocess.CompletedProcess([], 1, b"", b"private details"),
                    subprocess.CompletedProcess([], 0, "private"),
                    subprocess.CompletedProcess([], 0, '{"ok":true,"identity":"bot","data":{"messages":[],"has_more":false}}'),
                    response(message("om_valid"), message("om_bad", chat_id="oc_other&private=1")),
                    response(message("om_bad", create_time="private")),
                    response({"body": "private"})):
            self.run_cli.return_value = bad
            with self.assertRaises(source.ChatSourceError) as error:
                source.fetch(START, END, OWNER)
            self.assertNotIn("private", str(error.exception))
        self.run_cli.side_effect = subprocess.TimeoutExpired(["private"], 1)
        with self.assertRaises(source.ChatSourceError) as error:
            source.fetch(START, END, OWNER)
        self.assertNotIn("private", str(error.exception))

    def test_requires_an_account_and_an_aware_range(self):
        for args in ((START, END, ""), (START.replace(tzinfo=None), END, OWNER), (END, START, OWNER)):
            with self.assertRaises(source.ChatSourceError):
                source.fetch(*args)
        self.run_cli.assert_not_called()


if __name__ == "__main__":
    unittest.main()
