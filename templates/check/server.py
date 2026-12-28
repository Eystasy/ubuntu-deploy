#!/usr/bin/env python3
"""检测页接口 /api/info：返回访问者的出口 IP 信息和部分请求头。只用标准库，只监听本机。"""
import ipaddress
import json
import os
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(os.environ.get('CHECK_PORT', '8790'))
# 只回显这几个头，避免把 Cookie、Authorization 等带出去。
HEADERS = ('Accept', 'Accept-Language', 'Accept-Encoding', 'User-Agent', 'DNT',
           'Sec-CH-UA', 'Sec-CH-UA-Platform', 'Sec-CH-UA-Mobile')
CACHE = {}
TTL = 600


def get_json(url):
    request = urllib.request.Request(url, headers={'User-Agent': 'okkk-check'})
    with urllib.request.urlopen(request, timeout=5) as response:
        return json.load(response)


def from_ip_api(ip):
    data = get_json('http://ip-api.com/json/%s?fields=status,countryCode,regionName,city,org,isp,timezone,hosting' % ip)
    if data.get('status') != 'success':
        raise ValueError('ip-api failed')
    result = {'country': data.get('countryCode'), 'region': data.get('regionName'), 'city': data.get('city'),
              'org': data.get('org') or data.get('isp'), 'timezone': data.get('timezone'),
              'hosting': data.get('hosting'), 'source': 'ip-api.com'}
    return result


def from_db_ip(ip):
    data = get_json('https://api.db-ip.com/v2/free/%s' % ip)
    if not data.get('countryCode'):
        raise ValueError('db-ip failed')
    return {'country': data['countryCode'], 'region': data.get('stateProv'), 'city': data.get('city'),
            'source': 'db-ip.com'}


def lookup(ip):
    try:
        if not ipaddress.ip_address(ip).is_global:
            return {}
    except ValueError:
        return {}
    hit = CACHE.get(ip)
    if hit and time.time() - hit[0] < TTL:
        return hit[1]
    for source in (from_ip_api, from_db_ip):
        try:
            # 缺失的字段直接省略，页面会显示“无法判断”而不是扣分。
            result = {k: v for k, v in source(ip).items() if v is not None and v != ''}
        except (OSError, ValueError):
            continue
        if len(CACHE) >= 1000:
            CACHE.clear()
        CACHE[ip] = (time.time(), result)
        return result
    return {}


class Handler(BaseHTTPRequestHandler):
    timeout = 15

    def do_GET(self):
        if self.path.split('?')[0] != '/api/info':
            self.send_error(404)
            return
        # 只监听回环地址，X-Forwarded-For 由本机 Caddy 写入。
        ip = self.headers.get('X-Forwarded-For', self.client_address[0]).split(',')[-1].strip()
        headers = {name: self.headers[name] for name in HEADERS if self.headers.get(name)}
        body = json.dumps(dict(lookup(ip), ip=ip, headers=headers)).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass  # 不记录访问者 IP


if __name__ == '__main__':
    ThreadingHTTPServer(('127.0.0.1', PORT), Handler).serve_forever()
