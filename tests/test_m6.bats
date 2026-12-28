#!/usr/bin/env bats

setup() {
  export OKKK_STATE_DIR="$BATS_TEST_TMPDIR/state"
  export OKKK_LOG_DIR="$BATS_TEST_TMPDIR/log"
  export OKKK_CRED_FILE="$BATS_TEST_TMPDIR/creds"
  export OKKK_CONFIG_FILE="$BATS_TEST_TMPDIR/config.env"
  mkdir -p "$OKKK_STATE_DIR" "$OKKK_LOG_DIR"
  : > "$OKKK_CONFIG_FILE"
}

@test "version command identifies v1.4.0" {
  run bash "$BATS_TEST_DIRNAME/../okk" version
  [ "$status" -eq 0 ]
  [ "$output" = "okkk-deploy 1.4.0" ]
}

@test "help includes version command and safe uninstall guidance" {
  run bash "$BATS_TEST_DIRNAME/../okk" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"okk version"* ]]
  [[ "$output" == *"卸载模块（默认保留数据）"* ]]
}

@test "M6 acceptance and release documents exist" {
  [ -s "$BATS_TEST_DIRNAME/../docs/M6-acceptance.md" ]
  [ -s "$BATS_TEST_DIRNAME/../CHANGELOG.md" ]
  [ -s "$BATS_TEST_DIRNAME/../LICENSE" ]
}

@test "credential removal deletes Bark block and preserves other modules" {
  cat > "$OKKK_CRED_FILE" <<'CREDS'
## [bark] 2026-12-21
BARK_KEY=secret-device-key
## [linkding] 2026-12-21
LINKDING_PASSWORD=keep-this
CREDS
  run bash -c 'source "$1/lib/secrets.sh"; cred_remove bark BARK_KEY' _ "$BATS_TEST_DIRNAME/.."
  [ "$status" -eq 0 ]
  ! grep -q 'BARK_KEY' "$OKKK_CRED_FILE"
  ! grep -q 'secret-device-key' "$OKKK_CRED_FILE"
  grep -q 'LINKDING_PASSWORD=keep-this' "$OKKK_CRED_FILE"
}
