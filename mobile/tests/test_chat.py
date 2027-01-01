import concurrent.futures
import json
from pathlib import Path
import socket
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch, MagicMock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import chat
import workspace as ws

TEXT = '모바일에서 입력\n두 번째 줄 & 줄바꿈'
BODY = dict(workspace='window/ws', tab='t', pane='p', identity='fingerprint', text=TEXT, operation='ab'*16)


class ChatTests(unittest.TestCase):
    def test_dedupe_across_two_connections(self):
        with tempfile.TemporaryDirectory() as tmp, patch('chat.deliver',return_value='delivered') as deliver:
            with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
                results = list(pool.map(lambda _:chat.send(tmp,'phone',BODY), range(2)))
            self.assertIn('delivered',results)
            self.assertEqual(chat.send(tmp,'phone',BODY),'delivered')
            with self.assertRaises(chat.Changed):
                chat.send(tmp,'phone',dict(BODY,text='different'))
            deliver.assert_called_once()
            self.assertNotIn(TEXT.encode(),(Path(tmp)/'receipts.sqlite3').read_bytes())

    def test_uncertain_never_resent(self):
        with tempfile.TemporaryDirectory() as tmp, patch('chat.deliver',side_effect=TimeoutError) as send:
            self.assertEqual(chat.send(tmp,'pad',BODY),'uncertain')
            self.assertEqual(chat.send(tmp,'pad',BODY),'uncertain')
            send.assert_called_once()

    def test_no_wrong_session_or_unbound_shell(self):
        space = dict(id=BODY['workspace'],layout='test',host=ws.LOCAL)
        lay = dict(host=ws.LOCAL,tabs=[dict(id='t',root={'pane':'p'})],panes={'p':{'session':'test'}})
        with patch.object(ws.catalog,'__wrapped__',return_value=([space],[])), \
                patch('workspace.get_layout',return_value=lay), patch.object(ws.sm,'load',return_value={}), \
                patch('workspace.local_info',return_value=dict(state='idle',identity='different')), \
                patch('chat.subprocess.run') as cli:
            with self.assertRaises(chat.Changed): chat.target(BODY)
            lay['panes']['p']['session'] = None
            with self.assertRaises(chat.Changed): chat.target(BODY)
            cli.assert_not_called()

    def test_sleeping_remote_identity_survives_wake_but_not_stop_or_replacement(self):
        remote = dict(name='review', host='nuc', kind='codex', session='same', hold='/tmp/test.sock')
        peer = dict(remote, state='idle', reason='asleep')
        row = dict(remote, status='ended', lifecycle='asleep', state='idle', peer=peer)
        asleep = ws.remote_detail(row)
        wake = ws.remote_detail(dict(row, status='running', lifecycle='running'))
        self.assertEqual(asleep['state'], 'asleep')
        self.assertTrue(asleep['identity'])
        self.assertEqual(asleep['identity'], wake['identity'])
        for overrides in [dict(lifecycle='stopped'), dict(lifecycle='crashed', status='dead'),
                          dict(lifecycle=None), dict(state='blocked'), dict(peer=None), dict(session=None),
                          dict(peer=dict(peer, session='old')), dict(peer=dict(peer, hold='/tmp/other.sock')),
                          dict(peer=dict(peer, name='other')), dict(peer=dict(peer, state='blocked'))]:
            self.assertFalse(ws.remote_detail(dict(row, **overrides)).get('identity'), overrides)

    def test_wake_native_local_via_matching_mailbox_only(self):
        for kind in ('codex', 'agy', 'claude', 'freehand'):
            sid = 'a' * 32
            entry = dict(name='review', kind=kind, host=ws.LOCAL, session=sid,
                         hold='/nonexistent/review.sock', slept=True, driver=kind)
            space = dict(id=BODY['workspace'], layout='test', host=ws.LOCAL)
            layout = dict(host=ws.LOCAL, tabs=[dict(id='t',root={'pane':'p'})],
                          panes={'p':dict(session='review')})
            with patch.object(ws.catalog, '__wrapped__', return_value=([space], [])), \
                    patch('workspace.get_layout', return_value=layout), patch.object(ws.sm, 'read', return_value=entry), \
                    patch.object(ws.peer_core, 'read', return_value=entry) as mailbox, \
                    patch.object(ws.peer_core, 'asleep', return_value=True), \
                    patch('chat.subprocess.run') as send, patch('chat.codex') as codex, patch('chat.agy') as agy:
                key = ws.local_info('review')['identity']
                self.assertEqual(key, chat.fingerprint('review', ws.LOCAL, kind, sid))
                send.assert_not_called()
                send.return_value.returncode = 0
                send.return_value.stdout = b'{"stage":"queued"}'
                self.assertEqual(chat.deliver(dict(BODY, identity=key), 'b'*24), 'queued')
                codex.assert_not_called()
                agy.assert_not_called()
                send.assert_called_once()
                self.assertIn('review@' + ws.LOCAL, send.call_args.args[0])
                self.assertIn(sid, send.call_args.args[0])
                mailbox.return_value = dict(entry, session='changed')
                self.assertFalse(ws.local_info('review').get('identity'))

    def test_remote_sleep_rechecked_before_dispatch_and_no_duplicate_on_retry(self):
        space = dict(id=BODY['workspace'], layout='work', host='nuc')
        layout = dict(host='nuc', tabs=[dict(id='t', root={'pane':'p'})], panes={'p':dict(session='review')})
        peer = dict(name='review', host='nuc', kind='claude', session='same', hold='hold', reason='asleep')
        row = dict(peer, status='ended', lifecycle='asleep', state='idle', peer=peer)
        request = dict(BODY, identity=ws.remote_detail(row)['identity'])
        with tempfile.TemporaryDirectory() as tmp, patch.object(ws.catalog, '__wrapped__', return_value=([space], [])), \
                patch.object(ws.remote_layout, '__wrapped__', return_value=layout), \
                patch('workspace.remote', return_value=json.dumps(dict(sessions=[row]))) as lookup, \
                patch('chat.subprocess.run') as send:
            send.return_value.returncode = 0
            send.return_value.stdout = b'{"stage":"sending"}'
            self.assertEqual(chat.send(tmp, 'phone', request), 'queued')
            self.assertEqual(chat.send(tmp, 'phone', request), 'queued')
            lookup.assert_called_once_with('ls', '--host', 'nuc', '--name', 'review', '--json')
            for i, replacement in enumerate([dict(row, lifecycle='stopped'),
                    dict(row, session='new', peer=dict(peer, session='new'))]):
                lookup.return_value = json.dumps(dict(sessions=[replacement]))
                self.assertEqual(chat.send(tmp, 'phone', dict(request, operation=str(i)*32)), 'rejected')
            send.assert_called_once()
            self.assertEqual(send.call_args.kwargs['input'], TEXT.encode())
            self.assertEqual(send.call_args.args[0][1:9],
                             ['--json', 'say', 'review@nuc', '-', '--from', 'seol', '--session', 'same'])

    def test_codex_preserves_thread_and_active_turn(self):
        for state in ('idle','active','blocked'):
            api = MagicMock()
            api.call.side_effect = [{'thread':dict(id='same',status={'type':state})},
                                    {'data':[dict(id='current',status='inProgress')]}, {}]
            with patch('chat.CodexClient') as client, patch.object(ws.sm,'codex_ready',
                    return_value={'thread':'same','socket':'fixture'}):
                client.return_value.__enter__.return_value = api
                if state == 'blocked':
                    with self.assertRaises(chat.Changed): chat.codex({},'same',TEXT,'id')
                    self.assertEqual(api.call.call_count,1)
                    continue
                self.assertEqual(chat.codex({},'same',TEXT,'id'),'delivered')
                method, params = api.call.call_args.args
                self.assertEqual(method, 'turn/start' if state == 'idle' else 'turn/steer')
                self.assertEqual(params['threadId'],'same')
                self.assertEqual(params['input'][0]['text'],TEXT)
                self.assertEqual(params.get('expectedTurnId'), 'current' if state=='active' else None)
                self.assertNotIn('approvalPolicy',params)

    def test_remote_guard_and_stdin(self):
        info = dict(kind='claude',_session='same')
        with patch('chat.target',return_value=('test','nuc',info,None)), patch('chat.subprocess.run') as run:
            run.return_value.returncode=0
            run.return_value.stdout=b'{"stage":"accepted"}'
            self.assertEqual(chat.deliver(BODY,'0'*24),'accepted')
            argv=run.call_args.args[0]
            self.assertEqual(argv[1:5],['--json','say','test@nuc','-'])
            self.assertEqual(argv[argv.index('--session')+1],'same')
            self.assertEqual(run.call_args.kwargs['input'],TEXT.encode())

    def test_accepted_by_agy(self):
        with tempfile.TemporaryDirectory(dir='/tmp') as tmp, socket.socket(socket.AF_UNIX) as server:
            path=str(Path(tmp)/'adapter')
            server.bind(path)
            server.listen(1)
            server.settimeout(3)
            data=[]
            def listen():
                with server.accept()[0] as client:
                    data.append(json.loads(client.makefile('rb').readline()))
                    client.sendall(b'{"ok":true,"mode":"steer"}\n')
            worker=threading.Thread(target=listen)
            worker.start()
            self.assertEqual(chat.agy(dict(adapter_socket=path),'same',TEXT,'abc'),'delivered')
            worker.join()
            self.assertEqual(data,[dict(id='abc',session='same',text=TEXT)])


if __name__ == '__main__':
    unittest.main()
