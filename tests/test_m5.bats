#!/usr/bin/env bats

setup() {
  export OKKK_STATE_DIR="$BATS_TEST_TMPDIR/state"
  export OKKK_LOG_DIR="$BATS_TEST_TMPDIR/log"
  export OKKK_CRED_FILE="$BATS_TEST_TMPDIR/creds"
  export OKKK_CONFIG_FILE="$BATS_TEST_TMPDIR/config.env"
  mkdir -p "$OKKK_STATE_DIR" "$OKKK_LOG_DIR"
  : > "$OKKK_CONFIG_FILE"
}

@test "backup module dry-run describes retention and schedule" {
  run bash "$BATS_TEST_DIRNAME/../okk" --dry-run --yes install backup
  [ "$status" -eq 0 ]
  [[ "$output" == *"30 3 * * *"* ]]
  [[ "$output" == *"7 days"* ]]
  [[ "$output" == *"30 days"* ]]
}

@test "SSH hardening dry-run never changes SSH settings" {
  run bash "$BATS_TEST_DIRNAME/../okk" --dry-run --yes install ssh-hardening
  [ "$status" -eq 0 ]
  [[ "$output" == *"SSH-KEY-LOGIN-TESTED"* ]]
  [[ "$output" == *"sshd -t"* ]]
}

@test "Bark dry-run never prints a device key" {
  run bash "$BATS_TEST_DIRNAME/../okk" --dry-run --yes install bark
  [ "$status" -eq 0 ]
  [[ "$output" == *"prompt for Bark device key"* ]]
  [[ "$output" != *"BARK_KEY="* ]]
}

@test "Typecho site dry-run prepares isolated database and Caddy" {
  run env BASE_DOMAIN=ci.example.com bash "$BATS_TEST_DIRNAME/../okk" --dry-run --yes site add --type typecho --name ci-typecho --domain typecho.example.com --skip-dns-check
  [ "$status" -eq 0 ]
  [[ "$output" == *"tp_ci_typecho"* ]]
  [[ "$output" == *"Caddy PHP site fragment"* ]]
  [[ "$output" == *"credentials (redacted)"* ]]
}

@test "backup restore dry-run requires a manifest directory" {
  mkdir -p "$BATS_TEST_TMPDIR/snapshot"
  touch "$BATS_TEST_TMPDIR/snapshot/manifest.txt" "$BATS_TEST_TMPDIR/snapshot/filesystem.tar.gz"
  run bash "$BATS_TEST_DIRNAME/../okk" --dry-run backup restore "$BATS_TEST_TMPDIR/snapshot"
  [ "$status" -eq 0 ]
  [[ "$output" == *"pre-restore safety snapshot"* ]]
}

@test "M5 uninstall dry-runs preserve data and SSH rollback is available" {
  run bash "$BATS_TEST_DIRNAME/../okk" --dry-run --yes uninstall backup
  [ "$status" -eq 0 ]
  [[ "$output" == *"preserve backup archives"* ]]
  run bash "$BATS_TEST_DIRNAME/../okk" --dry-run --yes ssh-hardening rollback
  [ "$status" -eq 0 ]
  [[ "$output" == *"restore previous SSH config"* ]]
}
