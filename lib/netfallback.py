"""IPv6 不通时让本进程改走 IPv4（Python 的 urllib 没有 Happy Eyeballs）。"""
import os
import socket

_getaddrinfo = socket.getaddrinfo


def _ipv4_only(host, port, family=0, *args, **kwargs):
    return _getaddrinfo(host, port, socket.AF_INET, *args, **kwargs)


def prefer_working_family(host, port=443):
    """IPv6 在 CF_IPV6_TIMEOUT 秒（默认 3）内连不上且有 IPv4 可用时，只用 IPv4。"""
    try:
        timeout = float(os.environ.get('CF_IPV6_TIMEOUT') or 3)
    except ValueError:
        timeout = 3.0
    try:
        infos = _getaddrinfo(host, port, 0, socket.SOCK_STREAM)
    except OSError:
        return  # 解析失败交给后续请求报错
    v6 = [i for i in infos if i[0] == socket.AF_INET6]
    if not v6 or not any(i[0] == socket.AF_INET for i in infos):
        return
    family, kind, proto, _, address = v6[0]
    try:
        with socket.socket(family, kind, proto) as sock:
            sock.settimeout(timeout)
            sock.connect(address)
    except OSError:
        socket.getaddrinfo = _ipv4_only
        print('  IPv6 无法连接 %s，改用 IPv4' % host, flush=True)
