#!/usr/bin/env bats

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export OKKK_CONFIG_FILE="$BATS_TEST_TMPDIR/no-config"
  export OKKK_STATE_DIR="$BATS_TEST_TMPDIR/state"
  export STATE_DIR="$OKKK_STATE_DIR"
  export OKKK_LOG_DIR="$BATS_TEST_TMPDIR/log"
  export OKKK_CRED_FILE="$BATS_TEST_TMPDIR/credentials"
  export APP_ROOT="$BATS_TEST_TMPDIR/apps"
  export APP_REGISTRY_DIR="$BATS_TEST_TMPDIR/registry"
}

@test "M4 apps have independent dry-run plans and localhost ports" {
  local module domain port
  for module in nezha kuma vaultwarden memos linkding; do
    run env BASE_DOMAIN=example.test bash "$ROOT/okk" --dry-run --yes install "$module"
    [ "$status" -eq 0 ]
    [[ "$output" == *"127.0.0.1"* ]]
    [[ "$output" == *"Caddy reverse_proxy"* ]]
    [[ "$output" == *"state $module=installed"* ]]
  done
}

@test "Compose templates publish only loopback and have memory limits" {
  local template
  for template in "$ROOT"/templates/compose/*.yaml; do
    grep -Eq '127\.0\.0\.1:[0-9]+:[0-9]+' "$template"
    grep -Eq 'mem_limit: [0-9]+m' "$template"
    ! grep -Eq '^[[:space:]]+-[[:space:]]+"?[0-9]+:[0-9]+' "$template"
  done
  ! grep -q -- '-plus' "$ROOT/templates/compose/linkding.yaml"
}

@test "Vaultwarden signup toggle dry-run does not require Docker" {
  mkdir -p "$APP_ROOT/vaultwarden"
  touch "$APP_ROOT/vaultwarden/.env" "$APP_ROOT/vaultwarden/compose.yaml"
  run bash "$ROOT/okk" --dry-run --yes vaultwarden signups off
  [ "$status" -eq 0 ]
  [[ "$output" == *"SIGNUPS_ALLOWED=false"* ]]
}

@test "app uninstall dry-run preserves persistent app data" {
  run bash "$ROOT/okk" --dry-run --yes uninstall memos
  [ "$status" -eq 0 ]
  [[ "$output" == *"docker compose --project-name okkk-memos down (preserve data)"* ]]
  [[ "$output" == *"preserve $APP_ROOT/memos and credentials"* ]]
}

@test "linkding credentials are never shown in dry-run" {
  run env BASE_DOMAIN=example.test bash "$ROOT/okk" --dry-run --yes install linkding
  [ "$status" -eq 0 ]
  [[ "$output" != *"LD_SUPERUSER_PASSWORD="* ]]
  [[ "$output" != *"ADMIN_PASSWORD="* ]]
}
