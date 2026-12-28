#!/usr/bin/env bats

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
}

# 用假的解析与套接字模拟 IPv6 通 / 不通，不访问网络。
probe() {
  PYTHONPATH="$ROOT/lib" PYTHONDONTWRITEBYTECODE=1 python3 - "$1" <<'PY'
import socket, sys
import netfallback as n
n._getaddrinfo = lambda h, p, family=0, *a, **k: [
    i for i in [(socket.AF_INET6, 1, 6, '', ('::1', p, 0, 0)), (socket.AF_INET, 1, 6, '', ('127.0.0.1', p))]
    if family in (0, i[0])]
socket.getaddrinfo = n._getaddrinfo
class Fake:
    def __init__(self, *a): pass
    def __enter__(self): return self
    def __exit__(self, *a): return False
    def settimeout(self, t): assert t == 3
    def connect(self, address):
        if sys.argv[1] == 'broken': raise socket.timeout()
socket.socket = Fake
n.prefer_working_family('example.com')
print('families', len(socket.getaddrinfo('example.com', 443)))
PY
}

@test "broken IPv6 falls back to IPv4" {
  run probe broken
  [ "$status" -eq 0 ]
  [[ "$output" == *"改用 IPv4"* ]]
  [[ "$output" == *"families 1"* ]]
}

@test "working IPv6 is left alone" {
  run probe ok
  [ "$status" -eq 0 ]
  [[ "$output" == "families 2" ]]
}
