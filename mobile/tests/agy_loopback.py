"""Exercise sm's installed native agy holder, with a disposable local ACP echo process."""
from pathlib import Path
import json
import os
import signal
import subprocess
import sys
import tempfile
import time

sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
import chat
from workspace import BIN, sm


def main():
    with tempfile.TemporaryDirectory(prefix='sm-test-',dir='/tmp') as temp:
        root=Path(temp)
        script = root/'echo.py'
        script.write_text('''import json,sys
for raw in sys.stdin:
    m=json.loads(raw)
    if 'id' not in m: continue
    out={}
    if m['method']=='initialize': out={'protocolVersion':1,'agentCapabilities':{'loadSession':True}}
    elif m['method']=='session/new': out={'sessionId':'4b102ba2-29b9-4335-b2a5-8b67a9eb61bb'}
    elif m['method']=='session/prompt':
        params=m['params']
        message={'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':'echo: '+params['prompt'][0]['text']}}
        print(json.dumps(dict(jsonrpc='2.0',method='session/update',params=dict(sessionId=params['sessionId'],update=message))),flush=True)
        out={'stopReason':'end_turn'}
    print(json.dumps(dict(jsonrpc='2.0',id=m['id'],result=out)),flush=True)
''')
        (root/'launch.json').write_text(json.dumps({'agy':[sys.executable,str(script)]}))
        state = root/'peer'
        state.mkdir()
        hold=str(root/'demo.sock')
        env=dict(PEER_CONFIG=str(root),PEER_STATE=str(state),PEER_BIN=str(BIN),PEER_NAME='smfixture')
        args=[str(BIN/'agy-tui'),'serve','--sock',hold,'--cwd',temp]
        for key,value in env.items():
            args.extend(['--env',key+'='+value])
        start=json.loads(subprocess.check_output(args+['--'],env={**os.environ,**env},timeout=10))
        try:
            for _ in range(80):
                rows=[json.loads(file.read_text()) for file in (state/'sessions').glob('*.json')]
                if rows and rows[0].get('adapter_socket'): break
                time.sleep(.1)
            assert rows and rows[0]['adapter_socket'].startswith(temp)
            row=rows[0]
            text='아이폰과 아이패드 채팅 확인'
            assert chat.agy(row,row['session'],text,'c'*24)=='delivered'
            for _ in range(50):
                tail=sm.ask_holder({'hold':hold},5,(30).to_bytes(4,'big'),13).decode()
                if 'echo: '+text in tail: break
                time.sleep(.08)
            assert 'echo: '+text in tail and tail.count(text)==2
            print('real agy-tui, isolated ACP: Korean input, ACK and echo OK')
        finally:
            try: os.kill(start['holder'],signal.SIGTERM)
            except ProcessLookupError: pass
            for _ in range(40):
                if not Path(hold).exists(): break
                time.sleep(.05)


if __name__=='__main__': main()
