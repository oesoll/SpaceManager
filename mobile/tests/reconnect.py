"""Reconnect a private test device across bridge stop, restart, and a different LAN certificate."""
import hashlib
import http.client
import json
import os
from pathlib import Path
import socket
import ssl
import subprocess
import sys
import tempfile
import urllib.parse

sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
import bridge


def main():
    with tempfile.TemporaryDirectory(prefix='sm-reconnect-') as tmp:
        root = Path(tmp)
        bridge.ROOT = root
        def cli(*args):
            return subprocess.check_output([str(Path(bridge.__file__).with_name('sm-mobile')),*args],
                env=dict(os.environ,SM_MOBILE_HOME=tmp),text=True,timeout=18).strip()
        with socket.socket() as sock:
            sock.bind(('127.0.0.1',0))
            port = sock.getsockname()[1]
        config = ['--port',str(port),'--host','127.0.0.1']
        try:
            cli('start',*config)
            fields=urllib.parse.parse_qs(urllib.parse.urlsplit(cli('link')).query)
            tls=ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
            tls.check_hostname=False
            tls.verify_mode=ssl.CERT_NONE
            def request(endpoint,body,key):
                c=http.client.HTTPSConnection('127.0.0.1',port,timeout=12,context=tls)
                try:
                    c.connect()
                    assert hashlib.sha256(c.sock.getpeercert(binary_form=True)).hexdigest()==fields['pin'][0]
                    c.request('POST','/v1/'+endpoint,json.dumps(body).encode(),
                              {'Content-Type':'application/json','Authorization':'Bearer '+key})
                    r=c.getresponse()
                    return r.status,json.loads(r.read() or '{}')
                finally:
                    c.close()
            key=request('pair',{'device':'iPad'},fields['code'][0])[1]['token']
            before=request('view',{'single':True},key)[1]['snapshot']
            assert before['frames']
            cli('stop')
            cli('start',*config)
            after=request('view',{'single':True},key)[1]['snapshot']
            assert after['spaces'] and after['frames']
            device=cli('devices').split()[0]
            cli('revoke',device)
            assert request('view',{},key)[0]==401
            print('same credential after restart, revoke rejected on next read')
            cli('stop')
            bridge.write('devices.json',{'test':{'remoteView':1}})
            bridge.identity('192.168.50.28')
            assert bridge.read('devices.json')=={'test':{'remoteView':1}}
            print('new LAN IP kept remote registration')
        finally:
            cli('stop')


if __name__=='__main__': main()
