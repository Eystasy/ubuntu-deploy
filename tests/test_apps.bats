#!/usr/bin/env bats

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export OKKK_CONFIG_FILE="$BATS_TEST_TMPDIR/config.env"
  export OKKK_STATE_DIR="$BATS_TEST_TMPDIR/state" OKKK_LOG_DIR="$BATS_TEST_TMPDIR/log"
  export OKKK_CRED_FILE="$BATS_TEST_TMPDIR/creds"
  export APP_ROOT="$BATS_TEST_TMPDIR/apps" APP_REGISTRY_DIR="$BATS_TEST_TMPDIR/registry"
  : >"$OKKK_CONFIG_FILE"
}

@test "newapi and notes use api and ns subdomains" {
  run bash "$ROOT/okk" --dry-run --yes --set BASE_DOMAIN=okkk.top 68
  [ "$status" -eq 0 ]
  [[ "$output" == *"Caddy reverse_proxy api.okkk.top -> 127.0.0.1:3000"* ]]
  run bash "$ROOT/okk" --dry-run --yes --set BASE_DOMAIN=okkk.top 69
  [ "$status" -eq 0 ]
  [[ "$output" == *"Caddy reverse_proxy ns.okkk.top -> 127.0.0.1:1234"* ]]
}

@test "optional apps are off by default and join deploy when enabled" {
  run bash "$ROOT/okk" --dry-run --yes --set BASE_DOMAIN=example.com deploy
  [ "$status" -eq 0 ]
  [[ "$output" != *"===== New API"* && "$output" != *"===== Notes"* ]]
  run bash "$ROOT/okk" --dry-run --yes --set BASE_DOMAIN=example.com --set INSTALL_PROFILE=nodocker \
    --set DEPLOY_NEWAPI=1 --set DEPLOY_NOTES=1 deploy
  [ "$status" -eq 0 ]
  [[ "$output" == *"===== New API api.example.com"* && "$output" == *"===== Notes ns.example.com"* ]]
  [[ "$output" != *失败* ]]
}

@test "uninstall keeps data for both apps" {
  run bash "$ROOT/okk" --dry-run --yes uninstall notes
  [[ "$output" == *"preserve /var/lib/notes"* ]]
  run bash "$ROOT/okk" --dry-run --yes uninstall newapi
  [[ "$output" == *"preserve $APP_ROOT/newapi"* ]]
}

@test "legacy caddy fragment is moved aside and restored on failure" {
  run bash -c '
    ROOT_DIR="$1" OKKK_DRY_RUN=0 OKKK_YES=1 APP_ID=notes APP_NAME=Notes
    source "$1/lib/common.sh"; source "$1/lib/local-app.sh"
    APP_ID=notes APP_NAME=Notes CADDY_CONF_DIR="$2"
    echo old >"$2/notes.caddy"
    caddy_add() { return 1; }
    local_app_publish notes "ns.example.com {}"' _ "$ROOT" "$BATS_TEST_TMPDIR"
  [ "$status" -ne 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/notes.caddy")" = old ]
}

@test "swap total is even and counts the existing 1G swap" {
  run bash -c 'cd "$1"; source lib/common.sh; source lib/state.sh; source modules/core/swap.sh
    OKKK_DRY_RUN=1; OKKK_YES=1
    _swap_active_bytes() { echo $((1073741824 - 4096)); }
    for spec in "2000000 3G" "1000000 1G"; do
      set -- $spec
      awk() { if [[ "$*" == */proc/meminfo* ]]; then echo "$KB"; else command awk "$@"; fi; }
      df() { printf "h\nx 0 0 20000000\n"; }
      KB=$1
      out="$(mod_install 2>&1)"; [[ "$out" == *"fallocate -l $2 "* ]] || { echo "bad $spec: $out"; exit 1; }
    done' _ "$ROOT"
  [ "$status" -eq 0 ]
}

@test "check page installs on the check subdomain" {
  run bash "$ROOT/okk" --dry-run --yes --set BASE_DOMAIN=okkk.top 46
  [ "$status" -eq 0 ]
  [[ "$output" == *"check.okkk.top"* && "$output" == *"state checkpage=installed"* ]]
}

@test "3x-ui and hysteria2 default to ui and hs subdomains" {
  run env OKKK_CONFIG_FILE="$BATS_TEST_TMPDIR/config.env" bash "$ROOT/okk" --dry-run --yes --set BASE_DOMAIN=example.com deploy
  [ "$status" -eq 0 ]
  [[ "$output" == *"ui.example.com"* ]]
  [[ "$output" == *"hs.example.com"* ]]
  [[ "$output" != *"xui.example.com"* ]]
  [[ "$output" != *"hy.example.com"* ]]
}

@test "magpie is optional, uses ai subdomain and keeps data" {
  run bash "$ROOT/okk" --dry-run --yes --set BASE_DOMAIN=okkk.top 56
  [ "$status" -eq 0 ]
  [[ "$output" == *"Caddy reverse_proxy ai.okkk.top -> 127.0.0.1:3430"* ]]
  run bash "$ROOT/okk" --dry-run --yes --set BASE_DOMAIN=example.com deploy
  [[ "$output" != *"===== magpie"* ]]
  run bash "$ROOT/okk" --dry-run --yes --set BASE_DOMAIN=example.com --set INSTALL_PROFILE=nodocker \
    --set DEPLOY_MAGPIE=1 deploy
  [ "$status" -eq 0 ]
  [[ "$output" == *"===== magpie ai.example.com"* && "$output" != *失败* ]]
  run bash "$ROOT/okk" --dry-run --yes uninstall magpie
  [[ "$output" == *"preserve $APP_ROOT/magpie"* ]]
}
