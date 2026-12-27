#!/usr/bin/env bats

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export OKKK_CONFIG_FILE="$BATS_TEST_TMPDIR/no-config"
  export OKKK_STATE_DIR="$BATS_TEST_TMPDIR/state"
  export STATE_DIR="$OKKK_STATE_DIR"
  export OKKK_LOG_DIR="$BATS_TEST_TMPDIR/log"
  export OKKK_CRED_FILE="$BATS_TEST_TMPDIR/credentials"
}

@test "Docker module dry-run prints official repository plan" {
  run bash "$ROOT/okk" --dry-run --yes install docker
  [ "$status" -eq 0 ]
  [[ "$output" == *"docker-ce"* ]]
  [[ "$output" == *"daemon.json"* ]]
}

@test "Hysteria2 module dry-run includes persistent UDP hopping" {
  run env HY2_DOMAIN=hs.example.com bash "$ROOT/okk" --dry-run --yes install hysteria2
  [ "$status" -eq 0 ]
  [[ "$output" == *"20000:40000"* ]]
  [[ "$output" == *"ufw"* ]]
}

@test "Hysteria2 supports custom listen and hopping ports" {
  run env HY2_DOMAIN=hs.example.com HY2_PORT=9443 HY2_HOP_START=21000 HY2_HOP_END=22000 bash "$ROOT/okk" --dry-run --yes install hysteria2
  [ "$status" -eq 0 ]
  [[ "$output" == *"9443/udp"* ]]
  [[ "$output" == *"21000:22000"* ]]
}

@test "3x-ui dry-run plans localhost binding and Caddy authentication" {
  run env XUI_DOMAIN=ui.example.com bash "$ROOT/okk" --dry-run --yes install xui
  [ "$status" -eq 0 ]
  [[ "$output" == *"127.0.0.1"* ]]
  [[ "$output" == *"basic_auth"* ]]
}

@test "3x-ui supports a custom Reality inbound port" {
  run env XUI_DOMAIN=ui.example.com XUI_REALITY_PORT=5443 bash "$ROOT/okk" --dry-run --yes install xui
  [ "$status" -eq 0 ]
  [[ "$output" == *"fw_allow 5443/tcp"* ]]
}

@test "Docker module uninstall refuses destructive global removal" {
  run bash "$ROOT/okk" --dry-run uninstall docker
  [ "$status" -ne 0 ]
  [[ "$output" == *"自动卸载已禁用"* ]]
}

@test "Docker daemon.json merge preserves unrelated user settings" {
  local target="$BATS_TEST_TMPDIR/daemon.json"
  mkdir -p "$BATS_TEST_TMPDIR/backups"
  printf '{"iptables":false,"data-root":"/srv/docker","log-driver":"journald","log-opts":{"max-file":"8"}}\n' > "$target"
  run env DOCKER_DAEMON_CONFIG="$target" BACKUP_DIR="$BATS_TEST_TMPDIR/backups" bash -c '
    source "$1/lib/common.sh"
    source "$1/modules/runtime/docker.sh"
    OKKK_DRY_RUN=0
    docker_validate_existing_config
    docker_write_daemon_config
  ' _ "$ROOT"
  [ "$status" -eq 0 ]
  run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["iptables"] is False and d["data-root"]=="/srv/docker" and d["log-driver"]=="json-file" and d["log-opts"]["max-file"]=="3" and d["log-opts"]["max-size"]=="10m"' "$target"
  [ "$status" -eq 0 ]
}

@test "Hysteria2 NAT rules are idempotent and removable" {
  local root="$BATS_TEST_TMPDIR/hy2"
  mkdir -p "$root"
  printf '# UFW fixture\n*filter\n:INPUT ACCEPT [0:0]\nCOMMIT\n' > "$root/before.rules"
  run env HY2_PORT=9443 HY2_HOP_START=21000 HY2_HOP_END=22000 HY2_BEFORE_RULES="$root/before.rules" BACKUP_DIR="$root/backups" bash -c '
    source "$1/lib/common.sh"
    source "$1/lib/state.sh"
    source "$1/modules/apps/hysteria2.sh"
    OKKK_DRY_RUN=0
    ufw() { return 0; }
    hy2_nat_install
    hy2_nat_install
    test "$(grep -c "^# BEGIN okkk:hysteria2-nat$" "$HY2_BEFORE_RULES")" -eq 1
    grep -q -- "--dport 21000:22000 -j REDIRECT --to-ports 9443" "$HY2_BEFORE_RULES"
    hy2_nat_remove
    ! grep -q "okkk:hysteria2-nat" "$HY2_BEFORE_RULES"
  ' _ "$ROOT"
  [ "$status" -eq 0 ]
}
