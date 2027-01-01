import concurrent.futures
import contextlib
import hashlib
import http.client
import json
from pathlib import Path
import ssl
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import bridge
import workspace


class HTTPS(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.TemporaryDirectory()
        cls.original = bridge.ROOT
        bridge.ROOT = Path(cls.dir.name)
        host = '127.0.0.1'
        bridge.identity(host)
        cls.server = bridge.Server((host, 0))
        cls.config = dict(host=host, port=cls.server.server_port)
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join()
        bridge.ROOT = cls.original
        cls.dir.cleanup()

    def invite(self):
        fields = parse_qs(urlsplit(bridge.invitation(self.config)).query)
        self.pin = fields['pin'][0]
        return fields['code'][0]

    def request(self, endpoint, key, body, extra=None):
        # Match the exact DER pin before sending credentials. The ephemeral leaf is not a CA.
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.check_hostname = False
        context.verify_mode = ssl.CERT_NONE
        with contextlib.closing(http.client.HTTPSConnection(**self.config, context=context, timeout=5)) as conn:
            conn.connect()
            self.assertEqual(hashlib.sha256(conn.sock.getpeercert(binary_form=True)).hexdigest(), self.pin)
            headers = {'Authorization': 'Bearer ' + key, 'Content-Type': 'application/json'}
            conn.request('POST', '/v1/' + endpoint, json.dumps(body), {**headers, **(extra or {})})
            response = conn.getresponse()
            return response.status, json.loads(response.read() or '{}')

    def test_concurrent_pair_is_single_use(self):
        invite = self.invite()
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(lambda d: self.request('pair', invite, {'device':d})[0], ['iPhone','iPad']))
        self.assertEqual(sorted(results), [200, 401])

    def test_expiry_and_permissions(self):
        code = self.invite()
        with patch('bridge.time.time', return_value=time.time() + bridge.TTL + 1):
            self.assertIsNone(bridge.pair(code,'iPhone'))
        self.assertEqual(self.request('view', code, {})[0], 401)
        self.assertEqual(self.request('view', code, {}, {'Origin':'https://example.com'})[0], 403)
        self.assertEqual(self.request('view', code, {}, {'Host':'localhost'})[0], 403)
        self.assertEqual(self.request('keys', code, {})[0], 404)
        self.assertEqual(self.request('pair', code, {'device':'unknown'})[0], 400)

    def test_independent_devices_and_unchanged_response(self):
        keys = [self.request('pair', self.invite(), {'device':d})[1]['token'] for d in ('iPhone','iPad')]
        self.assertNotEqual(*keys)
        with patch('workspace.view', return_value={'spaces': []}):
            code, data = self.request('view', keys[0], {})
            self.assertEqual(code, 200)
            self.assertEqual(self.request('view', keys[1], {'revision': data['revision']})[0], 204)
            store = bridge.read('devices.json')
            store.pop(bridge.digest(keys[0].encode()))
            bridge.write('devices.json', store)
            self.assertEqual(self.request('view', keys[0], {})[0], 401)
            self.assertEqual(self.request('view', keys[1], {})[0], 200)
        self.assertNotIn(keys[1], (bridge.ROOT/'devices.json').read_text())

    def test_wifi(self):
        self.assertTrue(bridge.private('192.168.1.1'))
        for host in ('0.0.0.0', '8.8.8.8', '169.254.169.254', '172.32.0.2'):
            self.assertFalse(bridge.private(host))


class Navigation(unittest.TestCase):
    def test_separate_mobile_selection(self):
        sidebar = [dict(id='ws', host=workspace.LOCAL, layout='test', name='테스트', selected=True, key=True)]
        ws = dict(workspace='test', host=workspace.LOCAL, cwd='/private', version=3, active_tab='one',
                  tabs=[dict(id='one',name='첫 탭',focus='a',root={'pane':'a'}),
                        dict(id='two',name='탭',focus='b',root={'dir':'row','children':[{'pane':'b'},{'pane':'c'}]})],
                  panes={'a':dict(session='work'), 'b':dict(session='other'), 'c':dict(session='third@nuc')})
        with patch('workspace.catalog', return_value=(sidebar, [])), patch('workspace.summary', return_value='idle'), \
             patch('workspace.get_layout', return_value=ws), patch('workspace.local_info',return_value=dict(kind='agy',state='idle')), \
             patch('workspace.remote_pane', return_value=dict(kind='claude', state='asleep', identity='remote')), \
             patch('workspace.frame',side_effect=lambda name, host, lines: dict(text=name, more=False)) as frame:
            phone = workspace.view(dict(workspace='ws', tab='two', pane='c', single=True))
            self.assertEqual(list(phone['frames']), ['c'])
            self.assertEqual(phone['details']['c']['identity'], 'remote')
            frame.assert_called_once_with('third','nuc',180)
            pad = workspace.view(dict(tab='two', pane='b'))
            self.assertEqual(set(pad['frames']),{'b','c'})
            baseline = workspace.view(dict(workspace='../x', tab='unknown', pane='third@nuc'))
            self.assertEqual(baseline['tab'], 'one')
            self.assertEqual(baseline['focus'], 'a')
            self.assertEqual(baseline['layout']['cwd'], '')
            self.assertEqual(ws['active_tab'], 'one')
            self.assertEqual(ws['tabs'][1]['focus'], 'b')


if __name__ == '__main__':
    unittest.main()
