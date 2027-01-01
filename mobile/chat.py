"""Deliver plain chat to the exact conversation shown, never to a terminal or an approval UI."""
import hashlib
import json
from pathlib import Path
import re
import socket
import sqlite3
import subprocess
import time

import workspace as ws
from peer_transport import CodexClient, RPCError

KINDS = {'agy', 'claude', 'codex', 'freehand'}
STAGES = {'accepted', 'delivered', 'queued', 'held', 'rejected', 'uncertain', 'failed'}


class Changed(Exception):
    pass


def fingerprint(name, host, kind, sid):
    if not sid or kind not in KINDS:
        return None
    return hashlib.sha256(json.dumps([name, host, kind, sid]).encode()).hexdigest()


def target(body):
    # Resolve ids against a new Mac layout, not a user-supplied name/host or a cached window.
    rows, _ = ws.catalog.__wrapped__()
    space = next((s for s in rows if s['id'] == body.get('workspace')), None)
    if not space:
        raise Changed()
    host, layout = space['host'], space['layout']
    ws.peer_core.valid_name(layout)
    ws.peer_core.valid_name(host)
    current = ws.get_layout(space) if host == ws.LOCAL else ws.remote_layout.__wrapped__(layout, host)
    pane = body.get('pane')
    tab = next((t for t in current['tabs'] if t['id'] == body.get('tab')), None)
    if not tab or pane not in ws.pane_ids(tab['root']) or not current['panes'][pane].get('session'):
        raise Changed()
    name, owner = ws.address(pane, current['panes'][pane], current['host'])
    if owner == ws.LOCAL:
        info = ws.local_info(name)
        # Sleeping native adapters have no live socket. Let peer queue the
        # original message and wake its exact session under sm's name lock.
        entry = None if info['state'] == 'asleep' else ws.sm.load(name)
    else:
        info = ws.remote_pane.__wrapped__(name, owner)
        entry = None
    if not info.get('identity') or info['identity'] != body.get('identity') or info['state'] in ('gone','blocked'):
        raise Changed()
    return name, owner, info, entry


def codex(entry, sid, text, op):
    ready = ws.sm.codex_ready(entry) or {}
    if ready.get('thread') != sid:
        raise Changed()
    with CodexClient(ready['socket']) as client:
        thread = client.call('thread/read', {'threadId':sid})['thread']
        state = thread['status']
        if (thread.get('id') != sid or thread.get('canAcceptDirectInput') is False or
                any('waiting' in str(v).lower() for v in state.get('activeFlags', []))):
            raise Changed()
        params = dict(threadId=sid, input=[dict(type='text',text=text)], clientUserMessageId=op)
        method = 'turn/start'
        if state['type'] == 'active':
            turns = client.call('thread/turns/list', dict(threadId=sid, limit=1, itemsView='notLoaded'))['data']
            active = next((v for v in turns if v['status']=='inProgress'), None)
            if not active:
                raise Changed()
            params['expectedTurnId'] = active['id']
            method = 'turn/steer'
        elif state['type'] != 'idle':
            raise Changed()
        if (ws.sm.codex_ready(entry) or {}).get('thread') != sid:
            raise Changed()
        client.call(method, params)
        return 'delivered'


def agy(row, sid, text, op):
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(6)
        client.connect(row['adapter_socket'])
        client.sendall(json.dumps(dict(id=op, session=sid, text=text),ensure_ascii=False).encode()+b'\n')
        with client.makefile('rb') as stream:
            reply = json.loads(stream.readline(8193))
        if reply.get('ok') is True and reply.get('mode') in ('start','steer'):
            return 'delivered'
        return 'rejected' if reply.get('ok') is False else 'uncertain'


def deliver(body, op):
    name, host, info, entry = target(body)
    text, sid, kind = body['text'], info['_session'], info['kind']
    if entry and ws.sm.codex_native(entry):
        return codex(entry, sid, text, op)
    if entry and ws.sm.native(entry):
        row = ws.peer_core.read(ws.peer_core.path('sessions',ws.peer_core.session_key(kind,sid)))
        if row and row.get('adapter_socket') and row.get('session') == sid and row.get('name') == name:
            return agy(row, sid, text, op)
    # Same path as sm's Mac notch. A remote peer checks the exact session again before delivery.
    result = subprocess.run([str(ws.BIN/'peer'),'--json','say',name+'@'+host,'-','--from','seol',
                             '--session',sid,'--id',op], input=text.encode(),capture_output=True,timeout=14)
    if result.returncode:
        return 'rejected' if b'recipient session changed' in result.stderr else 'uncertain'
    stage = json.loads(result.stdout).get('stage')
    if stage == 'sending':  # peer accepted the message and is dispatching it
        return 'queued'
    return stage if stage in STAGES else 'uncertain'


def send(root, device, body):
    text, operation = body.get('text'), body.get('operation')
    if not (isinstance(operation,str) and re.fullmatch('[a-f0-9]{32}',operation)
            and isinstance(text,str) and text.strip() and len(text.encode()) <= 16384 and '\x00' not in text):
        raise Changed()
    op = hashlib.sha256((device+operation).encode()).hexdigest()[:24]
    digest = hashlib.sha256(json.dumps(body,sort_keys=True).encode()).hexdigest()
    # Reserve before touching the backend. Concurrent calls and lost ACKs never execute twice.
    db = sqlite3.connect(str(Path(root)/'receipts.sqlite3'),timeout=5)
    try:
        db.execute('CREATE TABLE IF NOT EXISTS sends(id TEXT PRIMARY KEY, digest TEXT, stage TEXT, created REAL)')
        with db:
            fresh = db.execute('INSERT OR IGNORE INTO sends VALUES (?,?,?,?)',
                               (op,digest,'uncertain',time.time())).rowcount
        if not fresh:
            prior, stage = db.execute('SELECT digest,stage FROM sends WHERE id=?',(op,)).fetchone()
            if digest != prior:
                raise Changed()
            return stage
        try:
            stage = deliver(body,op)
        except (Changed, RPCError):
            stage = 'rejected'
        except (ValueError, OSError, KeyError, subprocess.SubprocessError, EOFError, TypeError):
            stage = 'uncertain'
        with db:
            db.execute('UPDATE sends SET stage=? WHERE id=?',(stage,op))
        return stage
    finally:
        db.close()
