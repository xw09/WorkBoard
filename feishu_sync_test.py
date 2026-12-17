"""Offline two-way sync tests with a temporary WorkBoard database and fake CLI."""
from contextlib import contextmanager, closing
from copy import deepcopy
from pathlib import Path
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parent))
import feishu_sync as ft
import feishu_import as importer

G = str(uuid.uuid4())
H = str(uuid.uuid4())
OWNER = 'test-owner'


def entry(guid=G, title='核对新版报告', due=None):
    return dict(guid=guid, status='todo', summary=title, due=due,
                members=[dict(id=OWNER, role='assignee')])


@contextmanager
def database(path):
    with closing(sqlite3.connect(path)) as db, db:
        db.row_factory = sqlite3.Row
        yield db


def queue(c,tid,fields):
    c.execute("""INSERT INTO feishu_outbox(task, rev, fields)
                 VALUES(?, (SELECT max(id) FROM history WHERE task=?), ?)
                 ON CONFLICT(task) DO UPDATE SET rev=excluded.rev, fields=fields|excluded.fields,
                 retry_at=0, resolution='', error=''""",(tid,tid,fields))


class Replica(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name)/'tasks.sqlite'
        with database(self.path) as db:
            db.executescript("""
                PRAGMA user_version=1;
                CREATE TABLE tasks(id INTEGER PRIMARY KEY,origin TEXT UNIQUE,title TEXT,
                                   source TEXT,state TEXT,phase TEXT DEFAULT '');
                CREATE TABLE history(id INTEGER PRIMARY KEY,task INTEGER,at REAL,note TEXT);
                CREATE TABLE meta(k TEXT PRIMARY KEY,v TEXT);
                CREATE TABLE desktop_plan(task INTEGER PRIMARY KEY,due TEXT,priority INTEGER);
            """)
        self.remote = {}
        self.writes = []
        self.hook = None
        self.tokens = {}
        for p in [patch.dict(os.environ,WORKBOARD_HOME=tmp.name),
                  patch.object(ft,'_identity',return_value=(OWNER,'test-account-hash')),
                  patch.object(ft,'_call',side_effect=self.api)]:
            p.start()
            self.addCleanup(p.stop)
        ft.run('enable')

    def api(self, resource, method, *args, body=None):
        self.assertEqual(resource,'tasks')
        if method == 'list':
            return dict(has_more=False,items=deepcopy(list(self.remote.values())))
        if method == 'get':
            g = ft.json.loads(args[1])['task_guid']
            return dict(task=deepcopy(self.remote[g]))
        self.writes.append((method,deepcopy(body)))
        if method == 'create':
            self.assertEqual(body['members'],[dict(id=OWNER,type='user',role='assignee')])
            self.assertFalse(set(body)-{'client_token','extra','members','summary','due','completed_at'})
            guid = self.tokens.setdefault(body['client_token'],str(uuid.uuid4()))
            row = dict(entry(guid),**body,creator=dict(id=OWNER))
            self.remote.setdefault(guid,row)
        else:
            self.assertEqual(method,'patch')
            guid = args[1]
            row = self.remote[guid]
            for k in body['update_fields']:
                if k in body['task']:
                    row[k] = body['task'][k]
                else:
                    row.pop(k,None)
        row['status'] = 'done' if int(row.get('completed_at') or 0)>0 else 'todo'
        if self.hook:
            hook,self.hook = self.hook,None
            hook()
        return dict(task=deepcopy(row))

    def sync(self):
        return ft.run('sync')['stats']

    def local(self, title='新建', state='待办'):
        with database(self.path) as c:
            tid = c.execute("INSERT INTO tasks(origin,title,source,state) VALUES(?,?,?,?)",
                            ('desktop-'+str(uuid.uuid4()),title,'本机',state)).lastrowid
            ft._log(c,tid,'桌面新增')
            c.execute("INSERT INTO desktop_plan VALUES(?,'',1)",(tid,))
            queue(c,tid,7)
            return tid

    def edit(self, tid, title=None, due=None, state=None):
        with database(self.path) as c:
            fields = 0
            if title is not None:
                c.execute('update tasks set title=? where id=?',(title,tid))
                fields |= ft.TITLE
            if due is not None:
                c.execute('update desktop_plan set due=? where task=?',(due,tid))
                fields |= ft.DUE
            if state is not None:
                c.execute('update tasks set state=? where id=?',(state,tid))
                fields |= ft.DONE
            ft._log(c,tid,'桌面更新')
            queue(c,tid,fields)

    def row(self, tid=1):
        with database(self.path) as c:
            return c.execute(ft.LOCAL+'WHERE t.id=?',(tid,)).fetchone()

    def test_create_patch_clear_complete_reopen(self):
        i = self.local()
        self.assertEqual(self.sync()['pushed'],1)
        guid = self.row()['guid']
        self.assertEqual(self.remote[guid]['summary'],'新建')
        self.edit(i,title='改名',due='2026-12-19',state='已完成')
        self.assertEqual(self.sync()['pushed'],1)
        self.assertEqual(self.remote[guid]['status'],'done')
        self.assertEqual(self.remote[guid]['summary'],'改名')
        self.assertEqual(ft.due_date(self.remote[guid]['due']),'2026-12-19')
        self.edit(i,due='',state='待办')
        self.assertEqual(self.sync()['pushed'],1)
        self.assertNotIn('due',self.remote[guid])
        self.assertEqual(self.remote[guid]['status'],'todo')
        self.assertEqual(self.sync()['pushed'],0)
        self.assertEqual(len(self.remote),1)
        self.assertEqual(len(self.writes),3)
        self.assertEqual(self.row()['source'],'本机')

    def test_inbound_after_link_and_no_echo(self):
        i = self.local()
        self.sync()
        g = self.row()['guid']
        self.remote[g].update(summary='飞书改',status='done',completed_at='123')
        self.assertEqual(self.sync()['completed'],1)
        self.assertEqual(self.row()['title'],'飞书改')
        self.remote[g].update(status='todo',completed_at='0')
        self.assertEqual(self.sync()['reopened'],1)
        self.assertEqual(self.row()['state'],'待办')
        self.assertEqual(len(self.writes),1)

    def test_duplicate_safe_timeout(self):
        self.local()
        def lost():
            raise TimeoutError()
        self.hook = lost
        self.assertEqual(self.sync()['pending'],1)
        self.assertIsNone(self.row()['guid'])
        with database(self.path) as c:
            c.execute('update feishu_outbox set retry_at=0')
        self.assertEqual(self.sync()['pending'],0)
        self.assertEqual(len(self.writes),1)
        self.assertEqual(len(self.remote),1)
        self.assertIn(self.row()['guid'],self.remote)

    def test_local_edit_during_create_preserved(self):
        i = self.local()
        self.hook = lambda:self.edit(i,title='第二次编辑')
        self.assertEqual(self.sync()['pending'],1)
        self.assertEqual(self.row()['title'],'第二次编辑')
        self.assertEqual(self.sync()['pushed'],1)
        self.assertEqual(self.remote[self.row()['guid']]['summary'],'第二次编辑')
        self.assertEqual(len(self.remote),1)

    def test_two_disjoint_changes(self):
        self.remote[G] = entry()
        self.sync()
        self.edit(1,title='本地标题')
        self.remote[G]['due'] = ft.due_payload('2026-12-23')
        self.assertEqual(self.sync()['pushed'],1)
        self.assertEqual(self.row()['local_due'],'2026-12-23')
        self.assertEqual(self.remote[G]['summary'],'本地标题')
        self.assertEqual(self.writes[0][1]['update_fields'],['summary'])

    def conflict(self, decision):
        self.remote[G] = entry()
        self.sync()
        self.edit(1,title='本地')
        self.remote[G]['summary'] = '远程'
        self.assertEqual(self.sync()['unresolved'],1)
        self.assertTrue(self.row()['error'].startswith('冲突'))
        self.assertFalse(self.writes)
        with database(self.path) as c:
            c.execute('update feishu_outbox set resolution=?,retry_at=0,error=""',(decision,))

    def test_remote_wins(self):
        self.conflict('remote')
        self.assertEqual(self.sync()['pending'],0)
        self.assertEqual(self.row()['title'],'远程')
        self.assertFalse(self.writes)

    def test_local_wins(self):
        self.conflict('local')
        self.assertEqual(self.sync()['pending'],0)
        self.assertEqual(self.remote[G]['summary'],'本地')

    def test_no_stale_overwrite(self):
        self.conflict('local')
        self.remote[G]['summary'] = '后续有新修改'
        self.assertEqual(self.sync()['pending'],1)
        self.assertFalse(self.writes)

    def test_historic_done_skipped_reopened_seen(self):
        self.remote[G] = dict(entry(),status='done',created_at='1200000000000')
        self.assertEqual(self.sync()['added'],0)
        self.remote[G]['status'] = 'todo'
        self.assertEqual(self.sync()['added'],1)
        self.assertFalse(self.writes)

    def test_preserve_time_and_no_extra_writes(self):
        self.remote[G] = entry(due=dict(timestamp='1704123896123',is_all_day=False))
        self.sync()
        prior = ft.dt.datetime.fromtimestamp(1704123896)
        self.edit(1,due=(prior+ft.dt.timedelta(days=2)).date().isoformat())
        self.assertEqual(self.sync()['pending'],0)
        self.assertEqual(int(self.remote[G]['due']['timestamp'])-1704123896123,2*86400000)
        self.assertFalse(self.remote[G]['due']['is_all_day'])

    def test_protect_sources(self):
        with database(self.path) as c:
            c.execute("INSERT INTO tasks(origin,title,source,state) VALUES('sample','旧任务','本机','待办')")
        self.sync()
        self.assertFalse(self.writes)
        self.local('secret=example')
        self.assertEqual(self.sync()['pending'],1)
        self.assertFalse(self.writes)

    def test_owner_must_still_be_assigned(self):
        self.remote[G] = entry()
        self.sync()
        self.edit(1,state='已完成')
        with patch.object(ft,'detail',return_value=dict(entry(),members=[dict(id='other',role='assignee')])):
            self.assertEqual(self.sync()['pending'],1)
        self.assertFalse(self.writes)

    def test_pagination(self):
        with patch.object(ft,'_call',side_effect=[dict(has_more=True,items=[entry()],page_token='p2'),
                                                  dict(has_more=False,items=[entry(H)])]):
            self.assertEqual(self.sync()['added'],2)
        self.assertFalse(self.writes)


    def test_disabled_by_default_and_cancel_queue(self):
        self.local()
        with patch.object(ft,'_identity',side_effect=AssertionError('unexpected login')):
            self.assertFalse(ft.run('disable')['enabled'])
            self.assertIsNone(self.row()['rev'])
            with self.assertRaises(ft.ReadFailure):
                ft.run('sync')
        ft.run('enable')
        self.assertEqual(self.sync()['pending'],0)
        self.assertEqual(self.writes,[])

    def test_account_switch_pauses_and_retains_queue(self):
        self.local()
        with patch.object(ft,'_identity',return_value=('different','another-hash')):
            with self.assertRaises(ft.ReadFailure):
                ft.run('sync')
            self.assertIsNotNone(self.row()['rev'])
            ft.run('disable')
            with self.assertRaises(ft.ReadFailure):
                ft.run('enable')
        self.assertFalse(self.writes)

    def test_manual_import_upgrade(self):
        ft.run('disable')
        with database(self.path) as c:
            importer.insert_tasks(c,[entry(G)],1)
        self.remote[G] = entry(G)
        ft.run('enable')
        self.assertEqual(self.row()['guid'],G)
        self.assertEqual(self.row()['state'],'待确认')
        self.edit(1,title='明确改名')
        self.assertEqual(self.sync()['pushed'],1)
        self.assertEqual(len(self.remote),1)
        self.assertEqual(self.remote[G]['summary'],'明确改名')

    def test_short_circuit_on_partial_page(self):
        self.local()
        with patch.object(ft,'_call',return_value={'items':[], 'has_more':True}):
            with self.assertRaises(ft.ReadFailure):
                self.sync()
        self.assertIsNotNone(self.row()['rev'])
        self.assertFalse(self.writes)

    def test_no_repeat_creation_after_permission_error(self):
        self.local()
        with patch.object(ft,'_call',side_effect=[dict(items=[],has_more=False),ft.NeedsReview('blocked')]):
            self.assertEqual(self.sync()['pending'],1)
        self.assertGreater(self.row()['retry_at'],ft.time.time()+86400)
        self.sync()
        self.assertFalse(self.writes)

    def test_merge_after_closure(self):
        self.remote[G] = entry()
        self.sync()
        self.remote[G].update(status='done',completed_at='1500000000000')
        self.assertEqual(self.sync()['completed'],1)
        self.remote[G].update(summary='远程新标题',status='todo',completed_at='0')
        self.assertEqual(self.sync()['reopened'],1)
        self.assertEqual(self.row()['title'],'远程新标题')

    def test_no_credentials_in_args(self):
        sample = subprocess.CompletedProcess([],0,b'{"ok":true,"identity":"user","data":{}}',b'')
        with patch.object(ft,'_call',real_call), patch.object(ft,'cli',return_value='/mock/lark-cli'), \
                patch.object(subprocess,'run',return_value=sample) as run:
            ft._call('tasks','create',body=dict(summary='test-private-title'))
            self.assertNotIn('test-private-title',str(run.call_args.args))
            self.assertIn('test-private-title',run.call_args.kwargs['input'].decode())
            sample.returncode = 10
            with self.assertRaises(ft.NeedsReview):
                ft._call('tasks','create',body=dict(summary='test-private-title'))
            self.assertNotIn('--yes',run.call_args.args[0])


real_call = ft._call
if __name__=='__main__':
    unittest.main()
