#!/usr/bin/env bats

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export OKKK_STATE_DIR="$BATS_TEST_TMPDIR/state" OKKK_LOG_DIR="$BATS_TEST_TMPDIR/log"
  export OKKK_CRED_FILE="$BATS_TEST_TMPDIR/creds" OKKK_CONFIG_FILE="$BATS_TEST_TMPDIR/config.env"
  export SITES_DIR="$BATS_TEST_TMPDIR/sites"
  : >"$OKKK_CONFIG_FILE"
}

@test "config is read literally, with CRLF, and never executed" {
  printf 'ADMIN_PASSWORD=a&b;c(d)#e\r\nBASE_DOMAIN="example.com" # 注释\r\nBARK_KEY=$(touch %s/pwned)\r\n' "$BATS_TEST_TMPDIR" >"$OKKK_CONFIG_FILE"
  run bash -c 'source "$1/lib/common.sh"; load_env_file "$2"; echo "$ADMIN_PASSWORD|$BASE_DOMAIN"' _ "$ROOT" "$OKKK_CONFIG_FILE"
  [ "$output" = 'a&b;c(d)#e|example.com' ]
  [ ! -e "$BATS_TEST_TMPDIR/pwned" ]
}

@test "preset passwords with quotes or dollar are rejected" {
  source "$ROOT/lib/secrets.sh"
  valid_preset_password 'Good-Pass#2026'
  ! valid_preset_password "bad'quote1"
  ! valid_preset_password 'bad$dollar1'
  ! valid_preset_password 'short'
}

@test "a failing command inside a module stops the module and marks it failed" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\nexit 1\n' >"$BATS_TEST_TMPDIR/bin/swapon"
  cp -a "$ROOT" "$BATS_TEST_TMPDIR/copy"
  cat >"$BATS_TEST_TMPDIR/copy/modules/core/swap.sh" <<'MOD'
mod_install() { false; echo SHOULD-NOT-PRINT; }
MOD
  run bash -c 'bash "$1/okk" --dry-run 21' _ "$BATS_TEST_TMPDIR/copy"
  [[ "$output" != *SHOULD-NOT-PRINT* ]]
  [[ "$output" == *"state swap=failed"* ]]
}

@test "numbered codes work in both forms" {
  run bash "$ROOT/okk" --dry-run --yes 32
  [[ "$output" == *"state caddy=installed"* ]]
  run bash "$ROOT/okk" --dry-run --yes 3 2
  [[ "$output" == *"state caddy=installed"* ]]
  run bash "$ROOT/okk" --dry-run 88
  [[ "$output" == *"maintain restore"* ]]
}

@test "every menu item has a unique number and an action" {
  source "$ROOT/lib/ui.sh"
  codes="$(printf '%s\n' "${MENU_ITEMS[@]}" | cut -d: -f1)"
  [ -z "$(sort <<<"$codes" | uniq -d)" ]
  for c in $codes; do
    declare -f menu_action | grep -qE "(^|[ |])$c( \||\))" || { echo "missing $c"; false; }
  done
}

@test "one-click deploy dry-run covers every component" {
  run bash "$ROOT/okk" --dry-run --yes --set BASE_DOMAIN=example.com deploy
  [ "$status" -eq 0 ]
  for s in "WordPress www.example.com" "Typecho web.example.com" WARP Hysteria2 "3x-ui" nezha vaultwarden linkding; do
    [[ "$output" == *"$s"* ]]
  done
  [[ "$output" != *失败* ]]
}

@test "deploy honours disabled components" {
  run bash "$ROOT/okk" --dry-run --yes --set BASE_DOMAIN=example.com --set DEPLOY_APPS=none --set HY2_DOMAIN=- --set TYPECHO_DOMAIN=- deploy
  [ "$status" -eq 0 ]
  [[ "$output" != *"===== Hysteria2"* && "$output" != *"===== Docker"* && "$output" != *"===== Typecho"* ]]
}

@test "hysteria rerun keeps custom routing sections" {
  cat >"$BATS_TEST_TMPDIR/hy.yaml" <<'Y'
listen: :8443
auth:
  type: password
  password: x
outbounds:
  - name: warp
    type: socks5
acl:
  inline:
    - warp(suffix:a.com)
Y
  run bash -c 'source "$1/modules/apps/hysteria2.sh"; hy2_extra_sections "$2"' _ "$ROOT" "$BATS_TEST_TMPDIR/hy.yaml"
  [[ "$output" == outbounds:* && "$output" == *"warp(suffix:a.com)"* && "$output" != *password* ]]
}
