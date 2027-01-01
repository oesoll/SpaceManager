"""Create only sm Mobile's dedicated Cloudflare resources. Nothing from Fine is reused."""
import argparse
import base64
import json
import os
from pathlib import Path
import plistlib
import secrets
import subprocess
import urllib.request
import urllib.error
from bridge import ROOT, write, read, remote_host

TUNNEL = 'sm-mobile-mac'


def api(path, body=None):
    key = (Path.home()/'.config/cloudflare/oesoll-token').read_text().strip()
    req = urllib.request.Request('https://api.cloudflare.com/client/v4' + path,
        data=json.dumps(body).encode() if body is not None else None,
        headers={'Authorization':'Bearer ' + key,'Content-Type':'application/json'})
    try:
        with urllib.request.urlopen(req, timeout=25) as response:
            result = json.load(response)
    except urllib.error.HTTPError as exc:
        try:
            errors = [str(x['code']) for x in json.load(exc)['errors']]
        except Exception:
            errors = []
        raise SystemExit('Cloudflare HTTP %s at %s (%s)' % (exc.code, path.split('/')[-1], ','.join(errors))) from None
    if not result['success']:
        raise SystemExit('Cloudflare refused the request')
    return result['result']


def agent(label, args):
    path = Path.home()/'Library/LaunchAgents'/(label + '.plist')
    spec = dict(Label=label, ProgramArguments=args, KeepAlive=True, RunAtLoad=True, ThrottleInterval=10,
                WorkingDirectory=str(Path(__file__).resolve().parent),
                EnvironmentVariables={'PATH':str(Path.home() / '.smux/bin') + ':' + str(Path.home() / 'bin') +
                                      ':/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin'},
                StandardOutPath=str(ROOT/(label+'.log')), StandardErrorPath=str(ROOT/(label+'.log')))
    domain = 'gui/' + str(os.getuid())
    if path.exists() and plistlib.loads(path.read_bytes()) != spec:
        raise SystemExit('Unexpected existing LaunchAgent ' + label)
    path.write_bytes(plistlib.dumps(spec))
    if subprocess.run(['launchctl','print',domain+'/'+label], capture_output=True).returncode:
        subprocess.run(['launchctl','bootstrap',domain,str(path)], check=True)


def setup(publish, DOMAIN):
    os.umask(0o077)
    ROOT.mkdir(parents=True,exist_ok=True)
    zone, = api('/zones?name=' + '.'.join(DOMAIN.split('.')[-2:]))
    account = '/accounts/' + zone['account']['id']
    dns = '/zones/' + zone['id'] + '/dns_records'
    state = read('provision.json')
    def save(): write('provision.json',state)
    records = api(dns + '?name=' + DOMAIN)
    if records and (len(records) != 1 or records[0]['content'] != state.get('tunnel','')+'.cfargotunnel.com'):
        raise SystemExit('Existing DNS name in use, nothing overwritten')
    access = account + '/access'
    if any(a.get('domain') == DOMAIN and a['id'] != state.get('app') for a in api(access + '/apps')):
        raise SystemExit('Existing Access app in use')
    if not state.get('tunnel'):
        key = base64.b64encode(secrets.token_bytes(32)).decode()
        tunnel = api(account + '/cfd_tunnel', dict(name=TUNNEL, tunnel_secret=key, config_src='local'))
        state['tunnel'] = tunnel['id']
        write('tunnel-credentials.json', dict(AccountTag=zone['account']['id'], TunnelID=tunnel['id'], TunnelSecret=key))
        save()
    if 'token' not in state:
        auth = api(access+'/service_tokens', dict(name='sm Mobile devices', duration='8760h'))
        state['token'] = auth['id']
        write('access.json',dict(clientID=auth['client_id'],clientSecret=auth['client_secret']))
        save()
    if 'app' not in state:
        app = api(access+'/apps',dict(name='sm Mobile',domain=DOMAIN,type='self_hosted',
                    app_launcher_visible=False,session_duration='24h',auto_redirect_to_identity=False))
        state['app'] = app['id']
        save()
    policies = access+'/apps/'+state['app']+'/policies'
    if 'policy' not in state:
        policy = api(policies,dict(name='sm devices',decision='non_identity',precedence=1,
                     include=[dict(service_token=dict(token_id=state['token']))],exclude=[],require=[]))
        state['policy'] = policy['id']
        save()
    rules = api(policies)
    if (len(rules)!=1 or rules[0]['decision']!='non_identity' or
            rules[0]['include'] != [{'service_token':{'token_id':state['token']}}]):
        raise SystemExit('Unexpected Access policy. Route disabled.')
    write('tunnel.json', {'tunnel':state['tunnel'],'credentials-file':str(ROOT/'tunnel-credentials.json'),
        'protocol':'http2','ingress':[{'hostname':DOMAIN,'service':'http://127.0.0.1:8777',
        'originRequest':{'httpHostHeader':DOMAIN}}, {'service':'http_status:404'}]})
    print('Access service policy checked for',DOMAIN,flush=True)
    if not publish:
        return
    agent('dev.seol.sm.mobile-origin', ['/usr/bin/python3',str(Path(__file__).resolve().with_name('bridge.py')),'origin'])
    agent('dev.seol.sm.mobile-tunnel', ['/opt/homebrew/bin/cloudflared','--no-autoupdate','tunnel',
                                        '--config',str(ROOT/'tunnel.json'),'run'])
    if not records:
        result = api(dns,dict(name=DOMAIN,type='CNAME',content=state['tunnel']+'.cfargotunnel.com',proxied=True,ttl=1))
        state['record'] = result['id']
        save()
    write('remote.json',dict(host=DOMAIN))
    print('Route enabled',DOMAIN)


if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--host',help='address for the tunnel; remembered after the first run')
    parser.add_argument('--publish',action='store_true')
    args=parser.parse_args()
    if not args.host and not read('tunnel.json'):
        parser.error('--host is needed the first time')
    setup(args.publish, args.host or remote_host())
