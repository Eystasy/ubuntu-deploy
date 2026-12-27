#!/usr/bin/env bats

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export OKKK_STATE_DIR="$BATS_TEST_TMPDIR/state"
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat > "$BATS_TEST_TMPDIR/bin/swapon" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
  chmod +x "$BATS_TEST_TMPDIR/bin/swapon"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

@test "swap module dry-run prints plan without touching the swapfile" {
  run bash "$ROOT/okk" --dry-run --yes install swap
  [ "$status" -eq 0 ]
  [[ "$output" == *"[dry-run] fallocate"* ]]
  [[ "$output" == *"vm.swappiness=10"* ]]
}

@test "base module dry-run opens SSH before enabling UFW" {
  run bash "$ROOT/okk" --dry-run --yes install base
  [ "$status" -eq 0 ]
  ssh_line="$(printf '%s\n' "$output" | grep -n 'ufw allow' | head -n1 | cut -d: -f1)"
  deny_line="$(printf '%s\n' "$output" | grep -n 'ufw default deny incoming' | cut -d: -f1)"
  enable_line="$(printf '%s\n' "$output" | grep -n 'ufw --force enable' | cut -d: -f1)"
  [ -n "$ssh_line" ] && [ -n "$deny_line" ] && [ -n "$enable_line" ]
  [ "$ssh_line" -lt "$deny_line" ] && [ "$deny_line" -lt "$enable_line" ]
}

@test "trim protected services are explicitly excluded" {
  source "$ROOT/modules/core/trim.sh"
  _trim_protected unattended-upgrades.service
  _trim_protected qemu-guest-agent.service
  _trim_protected ssh.service
  _trim_protected polkit.service
  _trim_protected cron.service
  _trim_protected systemd-networkd.service
  ! _trim_protected fwupd.service
}

@test "caddy module dry-run does not write system configuration" {
  run bash "$ROOT/okk" --dry-run --yes install caddy
  [ "$status" -eq 0 ]
  [[ "$output" == *"Caddy 官方稳定版 APT 源"* ]]
  [[ "$output" == *"80/tcp"* ]]
}

@test "ports command always lists the detected SSH port" {
  run bash "$ROOT/okk" ports
  [ "$status" -eq 0 ]
  [[ "$output" == *"SSH 管理"* ]]
}
