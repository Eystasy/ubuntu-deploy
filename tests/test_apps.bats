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
