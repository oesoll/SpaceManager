"""Read the running sm sidebar and the matching session-layer layouts. No attach, keys or focus."""
from concurrent.futures import ThreadPoolExecutor, TimeoutError as FutureTimeout
import functools
import json
from pathlib import Path
import re
import socket
import subprocess
import sys
import threading
import time

BIN = Path.home() / '.smux/bin'
sys.path.insert(0, str(BIN))
import sm_layout
import sm_session as sm
import peer_core

LOCAL = peer_core.host()
SOCKET = Path.home() / '.space-manager/control.sock'
PRIORITY = ['unknown', 'gone', 'asleep', 'idle', 'waiting', 'working', 'error', 'blocked']
READERS = ThreadPoolExecutor(max_workers=8)


def status(value):
    if value in PRIORITY:
        return value
    return {'running': 'working', 'waiting-on': 'waiting', 'failed': 'error',
            'ended': 'gone', 'dead': 'gone', 'stopped': 'gone'}.get(value, 'unknown')


def app(command):
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(2)
        client.connect(str(SOCKET))
        client.sendall(json.dumps(dict(command=command, args={})).encode() + b'\n')
        with client.makefile('rb') as stream:
            reply = json.loads(stream.readline(4 << 20))
        if reply.get('ok') is not True:
            raise OSError('sm is unavailable')
        return reply['result']


def remote(*args):
    return subprocess.run([str(BIN / 'sm-session'), *args], capture_output=True,
                          timeout=6, check=True, stdin=subprocess.DEVNULL).stdout


def cached(seconds, limit=48):
    """Coalesce simultaneous phone and tablet reads, retaining only a bounded in-memory snapshot."""
    def wrap(fn):
        lock, entries = threading.Lock(), {}

        @functools.wraps(fn)
        def read(*args):
            with lock:
                now = time.monotonic()
                if args in entries and entries[args][0] > now:
                    return entries[args][1]
            value = fn(*args)
            with lock:
                if len(entries) >= limit:
                    entries.pop(next(iter(entries)))
                entries[args] = time.monotonic() + seconds, value
            return value
        return read
    return wrap


def sleeper(name, host, entry, row):
    # sm reports an ended holder for both sleep and stop. Only the recorded
    # conversation with a matching peer mailbox can be woken by a message.
    kind, sid = entry['kind'], entry.get('session')
    if (sid and entry.get('hold') and row and row.get('name') == name and row.get('host') == host
            and row.get('session') == sid and row.get('kind') == kind and row.get('hold') == entry['hold']):
        return detail(name, host, kind, sid, 'asleep')
    return dict(kind=kind, state='gone')


def local_info(name):
    entry = sm.read(sm.entry_path(name))
    if not entry:
        return dict(kind='shell' if name.startswith('sh-') else 'unknown', state='gone')
    kind, sid = entry['kind'], entry.get('session')
    if not Path(entry['hold']).is_socket():
        if entry.get('slept') and sid and kind in peer_core.SPAWN_KINDS:
            row = peer_core.read(peer_core.path('sessions', peer_core.session_key(kind, sid)))
            if row and peer_core.asleep(row):
                return sleeper(name, LOCAL, entry, row)
        return dict(kind=kind, state='gone')
    if sm.codex_native(entry):
        sid = (sm.codex_ready(entry) or {}).get('thread') or sid
    row = {}
    if sid and kind in peer_core.SPAWN_KINDS:
        row = peer_core.read(peer_core.path('sessions', peer_core.session_key(kind, sid))) or {}
    return detail(name, LOCAL, kind, sid, status(row.get('state', 'idle')))


def detail(name, host, kind, sid, state):
    from chat import fingerprint
    return dict(kind=kind, state=state, _session=sid, identity=fingerprint(name,host,kind,sid)
                if state not in ('blocked','gone') else None)


def address(pane, spec, host):
    target = spec.get('session') or sm.pane_shell_name(pane)
    if '@' in target:
        target, host = target.rsplit('@', 1)
    return peer_core.valid_name(target), peer_core.valid_name(host)


@cached(2)
def catalog():
    rows = app('ws.list')
    windows = {w['id']: w for w in app('windows.list')}
    colors = {(w['id'], s['id']): s.get('folderColor') for w in app('state.dump')
              for s in w.get('workspaces', [])}
    result = []
    for row in rows:
        win = windows.get(row['window'], {})
        host, name = row.get('remoteHost') or LOCAL, row['layout']
        # A workspace has its own id even if another window shows the same layout.
        wid = row['window'] + '/' + row['id']
        result.append(dict(id=wid, name=row['name'], host=host, layout=name,
                           color=colors.get((row['window'], row['id'])),
                           selected=row['selected'], key=bool(win.get('isKey')),
                           appearance=win.get('appearance', 'system')))
    try:
        notices = [dict(id=str(n['id']), title=n.get('title') or '내 차례',
                        message=n.get('message') or '', workspace=n.get('workspace'))
                   for n in app('attention.list') if n.get('id')]
    except (ValueError, KeyError, OSError):
        notices = []
    return result, notices


@cached(3)
def remote_layout(name, host):
    return json.loads(remote('layout', name + '@' + host, '--json'))


def remote_detail(row):
    name, host = row['name'], row['host']
    peer = row.get('peer') or {}
    life = row.get('lifecycle')
    if (life == 'asleep' and peer.get('reason') == 'asleep'
            and 'blocked' not in (row.get('state'), peer.get('state'))):
        return sleeper(name, host, row, peer)
    if life in ('asleep', 'stopped', 'crashed') or row.get('status') in ('dead', 'ended'):
        return dict(kind=row['kind'], state='gone')
    return detail(name, host, row['kind'], row.get('session'),
                  status(row.get('state') or peer.get('state') or life))


@cached(6)
def remote_info(name, host):
    rows = json.loads(remote('ls', '--ws', name + '@' + host, '--json'))['sessions']
    return {(r['name'], r['host']): remote_detail(r) for r in rows}


@cached(6)
def remote_pane(name, host):
    # A pane can be attached to a session on a different machine from its layout.
    rows = json.loads(remote('ls', '--host', host, '--name', name, '--json'))['sessions']
    return next((remote_detail(r) for r in rows if (r['name'], r['host']) == (name, host)), {})


def get_layout(space):
    name, host = (peer_core.valid_name(space[k]) for k in ('layout', 'host'))
    return sm_layout.load(name) if host == LOCAL else remote_layout(name, host)


@cached(2)
def summary(name):
    try:
        layout = sm_layout.load(peer_core.valid_name(name))
        states = [local_info(n)['state'] for n, h in
                  (address(k, v, LOCAL) for k, v in layout['panes'].items()) if h == LOCAL]
        return max(states, key=PRIORITY.index, default='unknown')
    except (OSError, ValueError, KeyError):
        return 'unknown'


ANSI = re.compile(r'\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\)|.)|[\x00-\x08\x0b-\x1f\x7f]')


@cached(.6, 24)
def frame(name, host, lines):
    # sm tail renders public messages + tool rows, omits thoughts, and never resizes a PTY.
    raw = (sm.tail(name, lines) if host == LOCAL else
           remote('tail', name + '@' + host, '--lines', str(lines)))
    text = ANSI.sub('', raw[-196608:].decode('utf-8', 'replace')).strip('\n')
    return dict(text=text, more=len(raw) > 196608 or text.count('\n') >= lines - 1)


def pane_ids(node):
    if 'pane' in node:
        return [node['pane']]
    return [p for child in node['children'] for p in pane_ids(child)]


def view(request):
    rows, notices = catalog()
    spaces = [dict(row, state=summary(row['layout']) if row['host'] == LOCAL else 'unknown') for row in rows]
    if not spaces:
        return dict(spaces=[], notices=notices)
    # User input only selects from the Mac's own sidebar and tab/pane tree.
    space = next((s for s in spaces if s['id'] == request.get('workspace')), None)
    if not space:
        space = max(spaces, key=lambda s: (s['selected'], s['key']))
    reply = dict(spaces=spaces, notices=notices, current=space['id'])
    try:
        ws = get_layout(space)
    except (ValueError, KeyError, OSError, subprocess.SubprocessError):
        return dict(reply, issue='이 워크스페이스에 연결할 수 없어요.')
    if not ws.get('tabs'):
        return dict(reply, issue='열린 탭이 없어요.')
    selected = request.get('tab') or ws.get('active_tab')
    tab = next((t for t in ws['tabs'] if t['id'] == selected), None)
    if tab is None:
        tab = next((t for t in ws['tabs'] if t['id'] == ws.get('active_tab')), ws['tabs'][0])
    visible = pane_ids(tab['root'])
    focus = next((p for p in (request.get('pane'), tab.get('zoom'), tab.get('focus'))
                  if p in visible), visible[0])
    if request.get('single') or (tab.get('zoom') and not request.get('unzoom')):
        visible = [focus]
    # Never return cwd, environment, launch arguments, socket paths, or peer records.
    layout = dict(workspace=ws['workspace'], host=ws['host'], cwd='', version=ws['version'],
                  active_tab=ws.get('active_tab'), tabs=ws['tabs'],
                  panes={p: dict(session=v.get('session'), shell=bool(v.get('shell')))
                         for p, v in ws['panes'].items()})
    names = {k: address(k, v, ws['host']) for k, v in ws['panes'].items()}
    size = request.get('lines', 180)
    lines = size if isinstance(size, int) and size in (180, 540, 1500) else 180
    info = READERS.submit(remote_info, space['layout'], space['host']) if space['host'] != LOCAL else None
    attached = {addr: READERS.submit(remote_pane, *addr) for addr in {names[p] for p in visible if p in names}
                if addr[1] not in (LOCAL, space['host'])}
    futures = {p: READERS.submit(frame, *names[p], lines if p == focus else 180)
               for p in visible if p in names}
    frames, details, away = {}, {}, {}
    deadline = time.monotonic() + 6.5
    for pane, job in futures.items():
        try:
            frames[pane] = job.result(timeout=max(0, deadline - time.monotonic()))
        except (FutureTimeout, OSError, ValueError, subprocess.SubprocessError):
            frames[pane] = dict(text='', more=False, issue='화면을 읽을 수 없어요.')
    deadline = time.monotonic() + .4
    if info:
        try:
            away.update(info.result(timeout=.4))
        except (FutureTimeout, ValueError, OSError, KeyError, subprocess.SubprocessError):
            pass
    for address_key, job in attached.items():
        try:
            detail = job.result(timeout=max(0, deadline - time.monotonic()))
            if detail:
                away[address_key] = detail
        except (FutureTimeout, ValueError, OSError, KeyError, subprocess.SubprocessError):
            pass
    for pane, (name, host) in names.items():
        details[pane] = (local_info(name) if host == LOCAL else
                         away.get((name, host), dict(kind='unknown', state='unknown')))
    details = {p:{k:v for k,v in d.items() if k != '_session'} for p,d in details.items()}
    space['state'] = max((d['state'] for d in details.values()), key=PRIORITY.index, default='unknown')
    return dict(reply, layout=layout, tab=tab['id'], focus=focus, details=details, frames=frames)
