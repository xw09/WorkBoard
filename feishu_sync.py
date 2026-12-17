"""Opt-in WorkBoard task sync. Only explicit board actions enter the outbox.

No HTTP call holds a SQLite transaction. An outbox revision is acknowledged
only if it is still current. Remote changes never generate outbound events.
"""
import datetime as dt
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import time
import uuid
from contextlib import closing

from contextvars import ContextVar

sys.path.insert(0, str(Path(__file__).resolve().parent))
from feishu_import import cli, identity as _identity, ImportFailure

_session = ContextVar("feishu_identity")
PREFIX = 'feishu/task/'
GUID = re.compile(r'[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}', re.I | re.ASCII)
LINK = 'https://applink.feishu.cn/client/todo/detail?guid='
CLOSED = ('已完成', '已忽略')
TITLE, DUE, DONE = 1, 2, 4
HOLD = 253402300799


class ReadFailure(Exception):
    """Only fixed messages safe to display on the board."""


class NeedsReview(ReadFailure):
    pass


def check_identity():
    if _identity() != _session.get():
        raise ReadFailure('登录身份已变化，本轮同步已停止。请切回原账号。')


def owner_id():
    return _session.get()[0]


def cli_environment():
    return dict(os.environ, LARKSUITE_CLI_NO_UPDATE_NOTIFIER='1', LARKSUITE_CLI_NO_SKILLS_NOTIFIER='1')


def _call(*args, body=None):
    env = cli_environment()
    cmd = [cli(), 'task', *args, '--as', 'user', '--format', 'json']
    if body is not None:
        if args[:2] not in [('tasks', 'create'), ('tasks', 'patch')]:
            raise ValueError('unsupported write')
        cmd += ['--data', '-']
    p = subprocess.run(cmd, input=json.dumps(body, ensure_ascii=False).encode() if body else b'',
                       capture_output=True, timeout=35, env=env)
    if p.returncode:
        if p.returncode == 10:
            raise NeedsReview('操作需要飞书额外确认，已暂停。请在飞书原任务中核对')
        if b'missing_scope' in p.stderr or b'authorization' in p.stderr:
            raise ReadFailure('飞书任务授权不可用，请检查本人登录和任务读写权限')
        if body is not None:
            raise ReadFailure('飞书未确认写入，请检查权限和日期，将重试')
        raise ReadFailure('飞书任务读取失败，已保留上次结果')
    result = json.loads(p.stdout)
    if result.get('ok') is not True or result.get('identity') != 'user' or result.get('dry_run'):
        raise ReadFailure('飞书任务身份或返回异常，已保留上次结果')
    data = result['data']
    meta = result.get('meta') or {}
    if (data.get('truncated') or data.get('truncations') or meta.get('truncations')
            or meta.get('has_more') or (meta.get('pagination') or {}).get('complete') is False):
        raise ReadFailure('飞书任务分页未读完，已保留上次结果')
    return data


def due_date(value):
    all_day = isinstance(value, dict) and value.get('is_all_day') is True
    if isinstance(value, dict):
        value = value.get('timestamp') or value.get('date') or value.get('date_time')
    if value in (None, '', '0', 0):
        return ''
    s = str(value)
    if re.fullmatch(r'\d{10}|\d{13}', s):
        point = dt.datetime.fromtimestamp(int(s) / (1000 if len(s) == 13 else 1), dt.timezone.utc if all_day else None)
    else:
        point = dt.datetime.fromisoformat(s.replace('Z', '+00:00'))
    return (point if all_day else point.astimezone()).date().isoformat()


def due_payload(date, old=None):
    # A board edit only changes the calendar date. Preserve an existing clock time.
    day = dt.date.fromisoformat(date)
    if old and not old.get('is_all_day', False) and int(old.get('timestamp') or 0):
        stamp = int(old['timestamp'])
        moment = dt.datetime.fromtimestamp(stamp // 1000)
        moved = moment.replace(year=day.year, month=day.month, day=day.day)
        return dict(timestamp=str(int(moved.timestamp()) * 1000 + stamp % 1000), is_all_day=False)
    # All-day values are calendar dates, independent of the machine's time zone.
    stamp = dt.datetime.combine(day, dt.time(0), dt.timezone.utc)
    return dict(timestamp=str(int(stamp.timestamp()) * 1000), is_all_day=True)


def _title(text):
    if not isinstance(text, str) or not text.strip():
        raise ValueError('missing summary')
    if re.search(r'(?i)(?:github_pat_|ghp_|xox[baprs]-|AKIA[A-Z0-9]{16})', text):
        return '飞书任务 · 请打开来源核对敏感事项'
    text = re.sub(r'https?://\S+|(?:ou|oc|om|cli|file)_[a-zA-Z0-9_-]{8,}', '〔链接〕', text)
    text = ' '.join(re.sub(r'[\x00-\x1f\x7f]', ' ', text).split())
    return text[:139] + '…' if len(text) > 140 else text or '飞书任务 · 请打开来源查看'


def outbound_title(title):
    if not title.strip() or re.search(
            r'(?i)github_pat_|ghp_|xox[baprs]-|AKIA[A-Z0-9]{16}|sk-[\w-]{15,}|BEGIN .*KEY|'
            r'\bBearer\s+\S+|(?:password|token|secret|api_key|密码|密钥|验证码)\s*[=：:]\s*\S+|'
            r'[\x00-\x08\x0b\x0c\x0e-\x1f\u202a-\u202e\u2066-\u2069]', title):
        raise NeedsReview('标题为空或可能含凭据，请修改标题再同步')
    return title


def _hash(text):
    return hashlib.sha256(text.encode()).hexdigest()


def _mine(row):
    return any(m.get('role') == 'assignee' and m.get('id') == owner_id() for m in row.get('members', []))


def _done(row):
    if row.get('status') not in ('todo', 'done'):
        raise ReadFailure('飞书任务状态不完整')
    return row['status'] == 'done'


def _valid(row, guid=None):
    found = row.get('guid', '').lower()
    if not GUID.fullmatch(found) or (guid and found != guid):
        raise ReadFailure('飞书任务编号与请求不匹配')
    if not _mine(row):
        raise NeedsReview('当前账号不再是该任务负责人，已暂停写入')
    _done(row)
    _title(row['summary'])
    due_date(row.get('due'))
    return found


def assigned():
    # The raw list includes completed items, full due information and create tokens.
    current, seen, token = {}, set(), ''
    for _ in range(100):
        params = dict(type='my_tasks', page_size=100, user_id_type='open_id')
        if token:
            params['page_token'] = token
        page = _call('tasks', 'list', '--params', json.dumps(params))
        if not isinstance(page.get('items'), list):
            break
        for row in page['items']:
            guid = _valid(row)
            if guid in current and current[guid] != row:
                raise ReadFailure('飞书分页期间有任务变动，下轮重新同步')
            current[guid] = row
        if page.get('has_more') is False:
            return current
        token = page.get('page_token')
        if page.get('has_more') is not True or not token or token in seen:
            break
        seen.add(token)
    raise ReadFailure('飞书任务列表不完整，已保留上次结果')


def detail(guid):
    if not GUID.fullmatch(guid):
        raise NeedsReview('任务编号异常，已暂停写入')
    t = _call('tasks', 'get', '--params', json.dumps({'task_guid':guid}))['task']
    if t.get('guid', '').lower() != guid:
        raise ReadFailure('飞书原任务编号不匹配')
    return t


def _log(c, tid, note):
    return c.execute('INSERT INTO history(task,at,note) VALUES(?,?,?)',
                     (tid, time.time(), note)).lastrowid


def _meta(c, key, value):
    c.execute('INSERT OR REPLACE INTO meta(k,v) VALUES(?,?)', ('feishu_tasks_' + key, value))


def schema(c):
    with c:
        c.execute('BEGIN IMMEDIATE')
        for sql in (
            'desktop_plan(task INTEGER PRIMARY KEY,due TEXT NOT NULL,priority INTEGER NOT NULL)',
            'feishu_links(task INTEGER PRIMARY KEY,guid TEXT NOT NULL UNIQUE)',
            '''feishu_outbox(task INTEGER PRIMARY KEY,rev INTEGER NOT NULL,fields INTEGER NOT NULL,
               error TEXT NOT NULL DEFAULT '',retry_at REAL NOT NULL DEFAULT 0,resolution TEXT NOT NULL DEFAULT '')''',
            '''feishu_task_snapshot(task INTEGER PRIMARY KEY,title_hash TEXT NOT NULL,due TEXT NOT NULL,
               closed_history INTEGER NOT NULL DEFAULT 0,done INTEGER NOT NULL DEFAULT 0,
               signature TEXT NOT NULL DEFAULT '')''',
            'feishu_creates(task INTEGER PRIMARY KEY,token TEXT NOT NULL UNIQUE,started REAL NOT NULL)',
            'feishu_conflict(task INTEGER PRIMARY KEY,signature TEXT NOT NULL)'):
            c.execute('CREATE TABLE IF NOT EXISTS '+sql)
        c.execute("""INSERT OR IGNORE INTO feishu_links(task,guid)
                     SELECT id,substr(origin,?) FROM tasks WHERE origin GLOB 'feishu/task/*'""", (len(PREFIX)+1,))
        c.execute("INSERT OR IGNORE INTO meta(k,v) VALUES('feishu_tasks_since',?)",(str(int(time.time()*1000)),))


LOCAL = """SELECT t.id,t.title,t.origin,t.state,t.phase,t.source,coalesce(p.due,'') local_due,
           l.guid,s.title_hash,s.due previous_due,s.done,s.signature,s.closed_history,
           q.rev,q.fields,q.retry_at,q.resolution,q.error,(SELECT max(id) FROM history WHERE task=t.id) last_history
           FROM tasks t LEFT JOIN desktop_plan p ON t.id=p.task LEFT JOIN feishu_links l ON l.task=t.id
           LEFT JOIN feishu_task_snapshot s ON t.id=s.task LEFT JOIN feishu_outbox q ON q.task=t.id """


def _signatures(row):
    return [_hash(row['summary']), _hash(json.dumps(row.get('due') or {}, sort_keys=True)), _done(row)]


def _snapshot(c, tid, row, closed=0):
    c.execute("""INSERT INTO feishu_task_snapshot(task,title_hash,due,closed_history,done,signature)
                 VALUES(?,?,?,?,?,?) ON CONFLICT(task) DO UPDATE SET title_hash=excluded.title_hash,
                 due=excluded.due,closed_history=excluded.closed_history,done=excluded.done,
                 signature=excluded.signature WHERE signature!=excluded.signature OR closed_history!=excluded.closed_history""",
              (tid,_hash(_title(row['summary'])),due_date(row.get('due')),closed,int(_done(row)),json.dumps(_signatures(row))))


def _set_due(c, tid, due):
    c.execute("""INSERT INTO desktop_plan(task,due,priority) VALUES(?,?,0)
                 ON CONFLICT(task) DO UPDATE SET due=excluded.due WHERE due!=excluded.due""",(tid,due))


def _merge(c, old, remote, stats, force=0):
    """Apply inbound fields while preserving local workflow states and local-only preferences."""
    tid = old['id']
    rt, rd, done = _title(remote['summary']), due_date(remote.get('due')), _done(remote)
    title, state, due = old['title'], old['state'], old['local_due']
    if old['phase'] or (state=='已忽略' and not old['closed_history']) or (state in CLOSED and not force and
            not (old['done'] or (old['closed_history'] and old['closed_history']==old['last_history']))):
        stats['protected'] += 1
        return
    notes = []
    if title != rt and (force & TITLE or _hash(title) == old['title_hash']):
        # Never replace a manually entered private title with its display placeholder.
        if title != remote['summary']:
            title = rt
            notes.append('标题')
    if due != rd and (force & DUE or due == old['previous_due']):
        _set_due(c,tid,rd)
        notes.append('截止日')
    if done and state != '已完成':
        state = '已完成'
        stats['completed'] += 1
        notes.append('已完成')
        if _table(c,'pinned_slots'):
            c.execute('DELETE FROM pinned_slots WHERE task=?',(tid,))
    elif not done and state in CLOSED:
        state = '待办'
        stats['reopened'] += 1
        notes.append('重开')
    closed = old['closed_history'] if done else 0
    if notes:
        c.execute('UPDATE tasks SET title=?,state=? WHERE id=?',(title,state,tid))
        hid = _log(c,tid,'飞书任务 · '+'、'.join(notes))
        if done:
            closed = hid
        if state == old['state']:
            stats['updated'] += 1
    _snapshot(c,tid,remote,closed or 0)


def _table(c,name):
    return c.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?",(name,)).fetchone()

def _intent(c, tid):
    with c:
        c.execute("INSERT OR IGNORE INTO feishu_creates VALUES(?,?,?)",(tid,str(uuid.uuid4()),time.time()))
        return c.execute('SELECT * FROM feishu_creates WHERE task=?',(tid,)).fetchone()


def _bind(c, tid, remote):
    guid = _valid(remote)
    c.execute("INSERT INTO feishu_links(task,guid) VALUES(?,?)",(tid,guid))
    c.execute('DELETE FROM feishu_creates WHERE task=?',(tid,))
    _snapshot(c,tid,remote)
    _log(c,tid,'已关联飞书任务')


def _recover(c, current):
    # Recover the create-accepted / acknowledgement-lost case before importing anything.
    intents = {'workboard:'+r['token']:r['task'] for r in c.execute('SELECT * FROM feishu_creates')}
    if not intents:
        return
    with c:
        c.execute('BEGIN IMMEDIATE')
        for row in current.values():
            tid = intents.get(row.get('extra'))
            if tid and (row.get('creator') or {}).get('id') == owner_id():
                _bind(c,tid,row)


def _create(c, old):
    tid = old['id']
    title = outbound_title(old['title'])
    intent = _intent(c,tid)
    # Do not blindly issue another create for a very old ambiguous request.
    if time.time() - intent['started'] > 86400:
        raise NeedsReview('创建回执超时，请核对飞书中是否已有该任务')
    body = dict(summary=title, members=[dict(id=owner_id(),role='assignee',type='user')],
                client_token=intent['token'],extra='workboard:'+intent['token'])
    if old['local_due']:
        body['due'] = due_payload(old['local_due'])
    if old['state']=='已完成':
        body['completed_at'] = str(int(time.time()*1000))
    if not _still_queued(c, old):
        return
    remote = _call('tasks','create',body=body)['task']
    _valid(remote)
    with c:
        c.execute('BEGIN IMMEDIATE')
        _bind(c,tid,remote)
    return remote


def _still_queued(c, old):
    check_identity()
    return c.execute("""SELECT 1 FROM feishu_outbox q JOIN tasks t ON t.id=q.task
                        WHERE q.task=? AND q.rev=? AND t.phase='' AND t.state!='已忽略'""",
                     (old['id'],old['rev'])).fetchone() is not None


def _differences(old, row):
    fields = old['fields']
    different = 0
    if fields & TITLE and old['title'] not in (row['summary'], _title(row['summary'])):
        different |= TITLE
    if fields & DUE and old['local_due'] != due_date(row.get('due')):
        different |= DUE
    if fields & DONE and (old['state']=='已完成') != _done(row):
        different |= DONE
    return different


def _patch(c, old, row):
    guid, tid = old['guid'], old['id']
    _valid(row,guid)
    if old['resolution']=='remote':
        return row
    diff = _differences(old,row)
    if not diff:
        return row
    signature = _signatures(row)
    if old['signature']:
        base = json.loads(old['signature'])
        changed = [prev!=new for prev,new in zip(base,signature)]
    else:
        changed = [old['title_hash']!=_hash(_title(row['summary'])),
                   old['previous_due']!=due_date(row.get('due')), old['done']!=_done(row)]
    conflict = [name for i,name in enumerate(('标题','截止日','完成状态')) if diff & (1<<i) and changed[i]]
    if conflict:
        seen = c.execute('SELECT signature FROM feishu_conflict WHERE task=?',(tid,)).fetchone()
        if old['resolution']!='local' or not seen or seen[0]!=json.dumps(signature):
            with c:
                c.execute('INSERT OR REPLACE INTO feishu_conflict VALUES(?,?)',(tid,json.dumps(signature)))
            raise NeedsReview('冲突 · 两端都改了'+'、'.join(conflict)+'，请核对原任务后选择保留哪一版')
    task, keys = {}, []
    if diff & TITLE:
        keys.append('summary')
        task['summary'] = outbound_title(old['title'])
    if diff & DUE:
        keys.append('due')
        # Feishu clears a field named in update_fields but absent from task.
        if old['local_due']:
            task['due'] = due_payload(old['local_due'],row.get('due'))
    if diff & DONE:
        keys.append('completed_at')
        task['completed_at'] = str(int(time.time()*1000)) if old['state']=='已完成' else '0'
    if not _still_queued(c,old):
        return
    result = _call('tasks','patch','--task-guid',guid,body=dict(task=task,update_fields=keys))['task']
    _valid(result,guid)
    return result


def _push_one(c, old, current, stats):
    tid, guid, rev = old['id'], old['guid'], old['rev']
    if old['phase'] or old['state'] in ('已忽略','待确认授权') or (not guid and old['state']=='待确认'):
        raise ReadFailure('任务处于委托或待确认状态，暂缓写入')
    if not guid:
        result = _create(c,old)
        if result is None:
            return
        guid = result['guid'].lower()
        current[guid] = result
        # A prior request may have succeeded before a local change or crash.
        if _differences(old,result):
            old = c.execute(LOCAL+'WHERE t.id=?',(tid,)).fetchone()
            if old['rev'] != rev:
                return
            result = _patch(c,old,result)
    else:
        # Re-read the target just before patching, never trust a stale list or a pasted link.
        fresh = detail(guid)
        _valid(fresh,guid)
        current[guid] = fresh
        result = _patch(c,old,fresh)
    if result is None:
        return
    current[guid] = result
    if old['resolution']!='remote' and _differences(old,result):
        raise ReadFailure('飞书返回值与本机不一致，正在等待核对')
    check_identity()
    with c:
        c.execute('BEGIN IMMEDIATE')
        latest = c.execute(LOCAL+'WHERE t.id=?',(tid,)).fetchone()
        if latest['rev'] != rev or latest['phase']:
            # An edit during I/O wins. Keep the new revision pending.
            _snapshot(c,tid,result)
            return
        _merge(c,latest,result,stats,force=old['fields'])
        c.execute('DELETE FROM feishu_outbox WHERE task=? AND rev=?',(tid,rev))
        c.execute('DELETE FROM feishu_conflict WHERE task=?',(tid,))
        stats['pushed'] += 1


def _push(c, current, stats):
    _recover(c,current)
    rows = c.execute(LOCAL+'WHERE q.retry_at<=? ORDER BY q.rev LIMIT 20',(time.time(),)).fetchall()
    for old in rows:
        try:
            _push_one(c,old,current,stats)
        except Exception as e:
            text = str(e) if isinstance(e,ReadFailure) else '暂未收到飞书确认，将自动重试'
            retry = HOLD if isinstance(e,NeedsReview) else time.time()+60
            with c:
                c.execute("""UPDATE feishu_outbox SET error=?,retry_at=?,resolution=''
                             WHERE task=? AND rev=?""",(text,retry,old['id'],old['rev']))


def _missing(c, current):
    # A missing row never proves closure. Require a matching task and explicit status/assignment.
    reassigned = set()
    for old in c.execute(LOCAL+"WHERE l.guid IS NOT NULL AND t.state NOT IN ('已完成','已忽略')").fetchall():
        guid = old['guid']
        if guid in current or old['rev'] is not None:
            continue
        try:
            row = detail(guid)
            if _mine(row):
                _valid(row,guid)
                current[guid] = row
            elif not _done(row):
                owners = [m.get('id') for m in row.get('members',[]) if m.get('role')=='assignee']
                if owners and all(owners) and owner_id() not in owners:
                    reassigned.add(guid)
        except (ReadFailure,ValueError,KeyError,TypeError,OSError,subprocess.SubprocessError):
            continue
    return reassigned


def _pull(c, current, reassigned, stats, stamp):
    with c:
        c.execute('BEGIN IMMEDIATE')
        known = {r['guid']: r for r in c.execute(LOCAL+'WHERE l.guid IS NOT NULL')}
        since = int(c.execute("SELECT v FROM meta WHERE k='feishu_tasks_since'").fetchone()[0])
        stats['total'] = sum(not _done(row) for row in current.values())
        for guid, row in reversed(list(current.items())):
            old = known.get(guid)
            if old:
                if old['rev'] is not None:
                    continue
                if old['phase'] and _done(row):
                    stats['unresolved'] += 1
                    continue
                _merge(c,old,row,stats)
                continue
            done = _done(row)
            if done and int(row.get('created_at') or 0)<since:
                continue
            state = '已完成' if done else '待办'
            tid = c.execute("INSERT INTO tasks(origin,title,source,state) VALUES(?,?,?,?)",
                            (PREFIX+guid,_title(row['summary']),LINK+guid,state)).lastrowid
            c.execute('INSERT INTO feishu_links VALUES(?,?)',(tid,guid))
            hid = _log(c,tid,'飞书任务 · 本人负责，已同步为'+state)
            _set_due(c,tid,due_date(row.get('due')))
            _snapshot(c,tid,row,hid if done else 0)
            stats['added'] += 1
        for guid, old in known.items():
            if guid in current or old['state'] in CLOSED or old['rev'] is not None:
                continue
            if guid not in reassigned or old['phase']:
                stats['unresolved'] += 1
                continue
            tid = old['id']
            c.execute("UPDATE tasks SET state='已忽略' WHERE id=?",(tid,))
            hid = _log(c,tid,'飞书任务 · 已转交其他负责人，本机归档')
            c.execute('UPDATE feishu_task_snapshot SET closed_history=? WHERE task=?',(hid,tid))
            stats['reassigned'] += 1
        stats['pending'] = c.execute("SELECT count(*) FROM feishu_outbox").fetchone()[0]
        stats['unresolved'] += c.execute("SELECT count(*) FROM feishu_outbox WHERE error!=''").fetchone()[0]
        _meta(c,'stats',json.dumps(stats))
        _meta(c,'until',stamp)
        c.execute("DELETE FROM meta WHERE k='feishu_tasks_error'")



def _value(c, key):
    row = c.execute('SELECT v FROM meta WHERE k=?', (key,)).fetchone()
    return row[0] if row else ''


def _set(c, key, value):
    c.execute('INSERT OR REPLACE INTO meta(k,v) VALUES(?,?)',(key,value))


def sync(c, enabling=False):
    identity = _identity()
    bound = _value(c, 'feishu_sync_binding')
    if (bound and bound != identity[1]) or (not enabling and not bound):
        raise ReadFailure('账号与本机任务库不匹配。请切回原账号，或为新账号选择独立的数据目录。')
    token = _session.set(identity)
    try:
        schema(c)
        stats = dict(total=0,added=0,updated=0,completed=0,reopened=0,reassigned=0,
                     unresolved=0,protected=0,pushed=0,pending=0)
        current = assigned()
        check_identity()
        if not enabling:
            _push(c,current,stats)
        reassigned = _missing(c,current)
        check_identity()
        _pull(c,current,reassigned,stats,dt.datetime.now().astimezone().replace(microsecond=0).isoformat())
        if enabling:
            with c:
                _set(c,'feishu_sync_binding',identity[1])
                _set(c,'feishu_sync_enabled','1')
        return stats
    except Exception as exc:
        msg = str(exc) if isinstance(exc,ReadFailure) else '飞书任务同步失败，本机记录与待同步修改已保留。'
        with c:
            _meta(c,'error',msg)
        raise ReadFailure(msg) from None
    finally:
        _session.reset(token)


def run(mode):
    if mode not in ('sync','enable','disable'):
        raise ReadFailure('仅支持 enable、sync 或 disable。')
    directory = Path(os.environ.get('WORKBOARD_HOME') or Path.home() / 'Library/Application Support/WorkBoard')
    path = directory/'tasks.sqlite'
    if not path.is_absolute() or path.is_symlink() or not path.is_file():
        raise ReadFailure('请先运行 WorkBoard，并检查本机数据目录。')
    with path.with_suffix('.feishu_tasks.lock').open('a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        with closing(sqlite3.connect(path.as_uri()+'?mode=rw',uri=True,timeout=8)) as c:
            c.row_factory = sqlite3.Row
            if c.execute('PRAGMA user_version').fetchone()[0] != 1:
                raise ReadFailure('本机任务库版本不兼容。')
            enabled = _value(c, 'feishu_sync_enabled') == '1'
            if mode == 'disable':
                # Stop offline too. Keep the account pin, links and the local tasks.
                with c:
                    c.execute('BEGIN IMMEDIATE')
                    _set(c,'feishu_sync_enabled','0')
                    for table in ('feishu_outbox','feishu_conflict'):
                        if _table(c, table):
                            c.execute('DELETE FROM '+table)
                    c.execute("DELETE FROM meta WHERE k='feishu_tasks_error'")
                return dict(enabled=False,pending=0,message='已停用双向同步。未发送的改动仅留在本机。')
            if mode == 'sync' and not enabled:
                raise ReadFailure('双向同步未开启。')
            stats = sync(c,enabling=mode=='enable' and not enabled)
            msg = '飞书在办 {total} 条，新增 {added} 条，回写确认 {pushed} 条，待同步 {pending} 条。'.format(**stats)
            if stats['unresolved']:
                msg += '有 %d 条需核对。'%stats['unresolved']
            return dict(enabled=True,pending=stats['pending'],message=msg,stats=stats)


def main(args):
    os.umask(0o077)
    try:
        print(json.dumps(run(args[0] if len(args)==1 else ''),ensure_ascii=False))
        return 0
    except (ReadFailure,ImportFailure) as exc:
        error = str(exc)
    except Exception:
        error = '请检查本机任务库、lark-cli 及授权状态。'
    print(json.dumps(dict(error=error),ensure_ascii=False))
    return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
