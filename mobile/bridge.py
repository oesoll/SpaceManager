"""Local HTTPS endpoint for sm Mobile. Only a single-use invitation can enroll a device."""
import argparse
import urllib.parse
import contextlib
import fcntl
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
import os
from pathlib import Path
import secrets
import signal
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time

import workspace
import chat

ROOT = Path(os.environ.get('SM_MOBILE_HOME', Path.home()/'.space-manager/mobile'))
TTL = 900


def write(name, data):
    with tempfile.NamedTemporaryFile(dir=ROOT, delete=False, mode='w') as f:
        json.dump(data, f)
    os.replace(f.name, ROOT/name)


def read(name):
    try:
        return json.loads((ROOT/name).read_bytes())
    except FileNotFoundError:
        return {}


def remote_host():
    """The tunnel's address. setup_remote.py writes it here before it starts the origin."""
    return read('tunnel.json')['ingress'][0]['hostname']


def digest(data):
    return hashlib.sha256(data).hexdigest()


@contextlib.contextmanager
def locked():
    with (ROOT/'auth.lock').open('a') as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        yield


def pair(invite, device):
    with locked():
        pending = read('invite.json')
        fingerprint = digest(invite.encode())
        if pending.get(fingerprint, 0) < time.time():
            return None
        pending.pop(fingerprint)
        devices = read('devices.json')
        token = secrets.token_urlsafe(32)
        devices[digest(token.encode())] = dict(id=secrets.token_hex(5), device=device, paired=int(time.time()))
        write('invite.json', pending)
        write('devices.json', devices)
        if read('qr.json').get('digest') == fingerprint:
            (ROOT/'pairing.png').unlink(missing_ok=True)
        return token


def authorized(token):
    return digest(token.encode()) in read('devices.json')


def private(host):
    address = ipaddress.IPv4Address(host)
    return any(address in ipaddress.IPv4Network(net) for net in
               ('10.0.0.0/8', '192.168.0.0/16', '172.16.0.0/12', '127.0.0.1/32'))


class Server(ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 12

    def __init__(self, addr, origin=False):
        self.slots = threading.BoundedSemaphore(12)
        super().__init__(addr, Handler)
        self.origin = origin
        if origin:
            assert addr[0] == '127.0.0.1'
            self.authority = remote_host()
            return
        self.authority = '%s:%d' % self.server_address
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(ROOT/'cert.pem', ROOT/'key.pem')
        self.socket = context.wrap_socket(self.socket, server_side=True, do_handshake_on_connect=False)

    def process_request(self, sock, addr):
        if not private(addr[0]) or not self.slots.acquire(blocking=False):
            self.shutdown_request(sock)
            return
        sock.settimeout(10)
        super().process_request(sock, addr)

    def process_request_thread(self, sock, addr):
        try:
            super().process_request_thread(sock, addr)
        finally:
            self.slots.release()

    def handle_error(self, request, client_address):
        # Never include headers, secrets, or session output in the server log.
        if not isinstance(sys.exc_info()[1], OSError):
            print('Request failed:', sys.exc_info()[0].__name__, file=sys.stderr, flush=True)


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *_):
        pass

    def reply(self, status, raw=b''):
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(raw)))
        if status >= 400:
            self.close_connection = True
            self.send_header('Connection', 'close')
        self.end_headers()
        self.wfile.write(raw)

    def do_POST(self):
        if (self.headers.get('Host') != self.server.authority or 'Origin' in self.headers or
                'Transfer-Encoding' in self.headers or self.headers.get_content_type() != 'application/json'):
            return self.reply(403)
        if self.path not in ('/v1/pair', '/v1/view', '/v1/send'):
            return self.reply(404)
        auth = self.headers.get('Authorization', '')
        if not auth.startswith('Bearer ') or len(auth) != 50:
            return self.reply(401)
        token = auth[7:]
        try:
            length = int(self.headers.get('Content-Length', '0'))
            if not 0 < length <= (65536 if self.path == '/v1/send' else 4096):
                return self.reply(413)
            body = json.loads(self.rfile.read(length))
            if not isinstance(body, dict) or any(type(v) not in (str, bool, int, type(None)) for v in body.values()):
                return self.reply(400)
        except (ValueError, RecursionError):
            return self.reply(400)
        if self.path == '/v1/pair':
            device = body.get('device')
            if device not in ('iPhone', 'iPad'):
                return self.reply(400)
            key = pair(token, device)
            if not key:
                return self.reply(401)
            return self.reply(200, json.dumps(dict(token=key)).encode())
        if not authorized(token):
            return self.reply(401)
        if self.path == '/v1/send':
            try:
                stage = chat.send(ROOT, digest(token.encode()), body)
            except (chat.Changed, UnicodeError):
                return self.reply(409)
            return self.reply(200, json.dumps(dict(stage=stage)).encode())
        try:
            data = json.dumps(workspace.view(body), ensure_ascii=False, separators=(',', ':')).encode()
        except (OSError, ValueError, KeyError, subprocess.SubprocessError):
            return self.reply(503)
        # Record only the first successful snapshot per device for pairing diagnostics.
        with locked():
            devices = read('devices.json')
            device = devices.get(digest(token.encode()))
            if not device:
                return self.reply(401)
            proof = 'remoteView' if self.server.origin else 'firstView'
            if proof not in device:
                device[proof] = int(time.time())
                write('devices.json', devices)
        revision = digest(data)
        if body.get('revision') == revision:
            return self.reply(204)
        extra = b''
        if not self.server.origin and body.get('wantRemote') is True and read('remote.json'):
            extra = b',"access":' + json.dumps(read('access.json')).encode()
        return self.reply(200, b'{"revision":"' + revision.encode() + b'","snapshot":' + data + extra + b'}')


def identity(host):
    if ((ROOT/'cert.pem').exists() and (ROOT/'key.pem').exists() and read('config.json').get('host') == host
            and not subprocess.run(['openssl','x509','-in',str(ROOT/'cert.pem'),'-checkend','86400','-noout'],
                                   capture_output=True).returncode):
        return
    subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-sha256', '-nodes', '-days', '365',
                    '-keyout', str(ROOT/'key.pem'), '-out', str(ROOT/'cert.pem'), '-subj', '/CN=sm Mobile',
                    '-addext', 'subjectAltName=IP:' + host, '-addext', 'basicConstraints=critical,CA:FALSE',
                    '-addext', 'extendedKeyUsage=serverAuth', '-addext', 'keyUsage=digitalSignature,keyEncipherment'],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    with locked():
        # Wi-Fi address and TLS rotation never revoke devices already using Cloudflare.
        if not (ROOT/'devices.json').exists():
            write('devices.json', {})
        if not (ROOT/'invite.json').exists():
            write('invite.json', {})


def invitation(config, qr=False, remote=False):
    secret = secrets.token_urlsafe(32)
    if remote:
        access = read('access.json')
        link = 'sm-mobile://pair?' + urllib.parse.urlencode(dict(host=remote_host(),
            code=secret, client=access['clientID'], secret=access['clientSecret']))
    else:
        der = ssl.PEM_cert_to_DER_cert((ROOT/'cert.pem').read_text())
        link = 'sm-mobile://pair?host=%s&port=%s&pin=%s&code=%s' % (
            config['host'], config['port'], digest(der), secret)
    with locked():
        valid = {key: end for key, end in read('invite.json').items() if end > time.time()}
        key = digest(secret.encode())
        if qr:
            valid.pop(read('qr.json').get('digest'), None)
            write('qr.json', dict(digest=key))
        valid[key] = time.time() + TTL
        write('invite.json', valid)
    return link


def serve(config):
    with (ROOT/'running.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with Server((config['host'], config['port'])) as server:
            write('runtime.json', dict(pid=os.getpid()))
            server.serve_forever()


def running():
    with (ROOT/'running.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return None
        except BlockingIOError:
            return read('runtime.json').get('pid')


def lan_address():
    for interface in ('en0', 'en1'):
        result = subprocess.run(['/usr/sbin/ipconfig', 'getifaddr', interface], capture_output=True, text=True)
        address = result.stdout.strip()
        if not result.returncode and private(address):
            return address
    raise SystemExit('맥에서 Wi-Fi 연결을 확인하세요.')


def remote_services(command):
    """Keep launchd policy consistent with an explicit stop, including across logins."""
    if not read('remote.json') or ROOT != Path.home()/'.space-manager/mobile':
        return False
    domain = 'gui/' + str(os.getuid())
    labels = ['dev.seol.sm.mobile-origin', 'dev.seol.sm.mobile-tunnel']
    active = True
    for label in reversed(labels) if command == 'stop' else labels:
        service = domain + '/' + label
        def loaded():
            return not subprocess.run(['launchctl','print',service],capture_output=True).returncode
        if command == 'stop':
            subprocess.run(['launchctl','disable',service], check=True)
            if loaded():
                subprocess.run(['launchctl','bootout',service], check=True)
        if command == 'start':
            subprocess.run(['launchctl','enable',service], check=True)
            if not loaded():
                path = Path.home()/'Library/LaunchAgents'/(label+'.plist')
                subprocess.run(['launchctl','bootstrap',domain,str(path)], check=True)
        active = loaded() and active
    return active


def main():
    parser = argparse.ArgumentParser(description='sm Mobile')
    parser.add_argument('command', choices=['origin', 'start', 'stop', 'serve', 'qr', 'link', 'status', 'devices', 'revoke'])
    parser.add_argument('device', nargs='?')
    parser.add_argument('--host')
    parser.add_argument('--lan', action='store_true')
    parser.add_argument('--port', type=int, default=8776)
    args = parser.parse_args()
    os.umask(0o077)
    ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    config = read('config.json')
    if args.command == 'origin':
        with Server(('127.0.0.1', 8777), origin=True) as origin:
            origin.serve_forever()
        return
    if args.command == 'serve':
        return serve(config)
    if args.command == 'devices':
        for d in read('devices.json').values():
            print(d['id'], d['device'], time.strftime('%Y-%m-%d %H:%M', time.localtime(d['paired'])), '원격 조회 확인' if d.get('remoteView') else '조회 확인' if d.get('firstView') else '대기')
        return
    if args.command == 'revoke':
        with locked():
            devices = read('devices.json')
            kept = {k: d for k, d in devices.items() if d['id'] != args.device}
            if len(kept) == len(devices):
                raise SystemExit('sm-mobile devices에서 기기 ID를 확인하세요.')
            write('devices.json', kept)
        print('기기 연결을 해제했습니다.')
        return
    pid = running()
    online = False if args.lan else remote_services(args.command)
    if args.command == 'stop':
        if pid:
            os.kill(pid, signal.SIGTERM)
            for _ in range(50):
                if not running():
                    break
                time.sleep(.05)
        with locked():
            write('invite.json', {})
            (ROOT/'pairing.png').unlink(missing_ok=True)
        return
    if args.command == 'start' and not pid and (not online or args.host):
        workspace.app('ping')
        host = args.host or lan_address()
        if not private(host) or not 1024 <= args.port <= 65535:
            raise SystemExit('사설 Wi-Fi 주소와 1024~65535 범위의 포트를 사용하세요.')
        identity(host)
        config = dict(host=host, port=args.port)
        write('config.json', config)
        with (ROOT/'server.log').open('a') as log:
            server = subprocess.Popen([sys.executable, str(Path(__file__).resolve()), 'serve'],
                                      stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
        for _ in range(75):
            if server.poll() is not None:
                break
            if running() == server.pid:
                pid = server.pid
                break
            time.sleep(.08)
        if not pid:
            raise SystemExit('연결 서버를 시작할 수 없습니다. ' + str(ROOT/'server.log'))
    if args.command in ('start', 'status'):
        print('sm Mobile', 'Cloudflare 연결 서비스 실행 중' if online else '원격 서비스 중지됨')
        print('Wi-Fi', 'https://%s:%d' % (config['host'], config['port']) if pid else '중지됨')
        return
    remote = online
    if not pid and not remote:
        raise SystemExit('sm-mobile start를 먼저 실행하세요.')
    link = invitation(config, qr=args.command == 'qr', remote=remote)
    if args.command == 'link':
        print(link)
    else:
        path = ROOT/'pairing.png'
        subprocess.run(['qrencode', '-o', str(path), '-m', '4', '-s', '10', '-l', 'M'],
                       check=True, input=link.encode())
        print(path)


if __name__ == '__main__':
    main()
