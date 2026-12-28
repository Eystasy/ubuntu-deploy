#!/usr/bin/env python3
"""通过 3x-ui 面板 API 幂等创建常用节点。

环境变量：XUI_TOKEN（API 令牌）、NODE_CERT / NODE_KEY（TLS 节点用的 Caddy 证书）。
参数：面板地址 节点域名 类型 端口 [Reality SNI]
输出：“端口 分享链接”（新建或已存在的本工具节点）；端口被其他入站占用时退出码 3。
"""
import base64
import json
import os
import secrets
import sys
import time
import urllib.parse
import urllib.request
import uuid

base, host, kind, port = sys.argv[1].rstrip('/'), sys.argv[2], sys.argv[3], int(sys.argv[4])
sni = sys.argv[5] if len(sys.argv) > 5 else 'www.microsoft.com'
remark = 'okkk-' + kind
head = {'Authorization': 'Bearer ' + os.environ['XUI_TOKEN'], 'Content-Type': 'application/json'}


def call(path, body=None, method=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(base + '/panel/api' + path, data=data, headers=head, method=method)
    with urllib.request.urlopen(req, timeout=20) as resp:
        out = json.load(resp)
    if not out.get('success'):
        raise SystemExit(out.get('msg') or path + ' failed')
    return out.get('obj')


def query(**params):
    return urllib.parse.urlencode(params)


def obj(value):
    return json.loads(value) if isinstance(value, str) else (value or {})


def tls_stream(network, **extra):
    cert, key = os.environ.get('NODE_CERT', ''), os.environ.get('NODE_KEY', '')
    if not cert or not key:
        raise SystemExit('缺少 TLS 证书路径')
    stream = {
        'network': network,
        'security': 'tls',
        'tlsSettings': {
            'serverName': host,
            'alpn': ['http/1.1'],
            'certificates': [{'certificateFile': cert, 'keyFile': key}],
        },
    }
    stream.update(extra)
    return stream


def build():
    """返回 (protocol, settings, streamSettings)。"""
    uid = str(uuid.uuid4())
    path = '/' + secrets.token_hex(8)
    client = {'email': remark, 'enable': True, 'subId': secrets.token_hex(8)}
    if kind == 'reality':
        keys = call('/server/getNewX25519Cert')
        client.update(id=uid, flow='xtls-rprx-vision')
        return 'vless', {'clients': [client], 'decryption': 'none'}, {
            'network': 'tcp', 'security': 'reality', 'tcpSettings': {'header': {'type': 'none'}},
            'realitySettings': {
                'target': sni + ':443', 'serverNames': [sni], 'privateKey': keys['privateKey'],
                'shortIds': [secrets.token_hex(4)],
                'settings': {'publicKey': keys['publicKey'], 'fingerprint': 'chrome'},
            },
        }
    if kind == 'vmess':
        client.update(id=uid, security='auto')
        return 'vmess', {'clients': [client]}, tls_stream('ws', wsSettings={'path': path, 'host': host})
    if kind == 'vless-ws':
        client.update(id=uid, flow='')
        return 'vless', {'clients': [client], 'decryption': 'none'}, tls_stream(
            'ws', wsSettings={'path': path, 'host': host})
    if kind == 'trojan':
        client.update(password=secrets.token_hex(16))
        return 'trojan', {'clients': [client]}, tls_stream('tcp', tcpSettings={'header': {'type': 'none'}})
    if kind == 'ss2022':
        client.update(password=base64.b64encode(secrets.token_bytes(16)).decode(), method='')
        return 'shadowsocks', {
            'method': '2022-blake3-aes-128-gcm',
            'password': base64.b64encode(secrets.token_bytes(16)).decode(),
            'network': 'tcp,udp',
            'clients': [client],
        }, {'network': 'tcp', 'security': 'none'}
    raise SystemExit('未知节点类型：' + kind)


def share_link(inbound_port, settings, stream):
    """从入站配置生成链接，新建和重复运行共用，保证链接可随时找回。"""
    client = settings['clients'][0]
    ws = stream.get('wsSettings', {})
    name = '#' + remark
    at = '%s:%d' % (host, inbound_port)
    if kind == 'reality':
        real = stream['realitySettings']
        return 'vless://%s@%s?%s%s' % (client['id'], at, query(
            type='tcp', security='reality', pbk=real['settings']['publicKey'], fp='chrome',
            sni=real['serverNames'][0], sid=real['shortIds'][0], flow='xtls-rprx-vision'), name)
    if kind == 'vmess':
        conf = {'v': '2', 'ps': remark, 'add': host, 'port': str(inbound_port), 'id': client['id'],
                'aid': '0', 'scy': 'auto', 'net': 'ws', 'type': 'none', 'host': host,
                'path': ws['path'], 'tls': 'tls', 'sni': host}
        return 'vmess://' + base64.b64encode(json.dumps(conf).encode()).decode()
    if kind == 'vless-ws':
        return 'vless://%s@%s?%s%s' % (client['id'], at, query(
            type='ws', security='tls', encryption='none', sni=host, host=host, path=ws['path']), name)
    if kind == 'trojan':
        return 'trojan://%s@%s?%s%s' % (client['password'], at, query(type='tcp', security='tls', sni=host), name)
    auth = ':'.join(urllib.parse.quote(part, safe='') for part in
                    (settings['method'], settings['password'], client['password']))
    # SS2022 的 userinfo 不做 base64，只做百分号编码。
    return 'ss://%s@%s%s' % (auth, at, name)


def main():
    for attempt in range(10):
        try:
            inbounds = call('/inbounds/list') or []
            break
        except OSError:
            if attempt == 9:
                raise
            time.sleep(2)
    for item in inbounds:
        if item.get('remark') == remark:
            print(item['port'], share_link(item['port'], obj(item['settings']), obj(item['streamSettings'])))
            return
    if any(item.get('port') == port for item in inbounds):
        sys.exit(3)
    protocol, settings, stream = build()
    call('/inbounds/add', {
        'remark': remark, 'enable': True, 'listen': '', 'port': port, 'protocol': protocol,
        'settings': json.dumps(settings), 'streamSettings': json.dumps(stream),
        'sniffing': json.dumps({'enabled': True, 'destOverride': ['http', 'tls', 'quic']}),
    })
    call('/server/restartXrayService', method='POST')
    print(port, share_link(port, settings, stream))


if __name__ == '__main__':
    main()
