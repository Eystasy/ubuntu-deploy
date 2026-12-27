#!/usr/bin/env bats

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  source "$ROOT/lib/common.sh"
  OKKK_DRY_RUN=1
}

@test "block_write dry-run does not create file" {
  tmp="$BATS_TEST_TMPDIR/example.conf"
  block_write "$tmp" "test" "hello"
  [ ! -e "$tmp" ]
}

@test "run dry-run succeeds without executing command" {
  # lib/common.sh 的 run() 会遮蔽 bats 的 run，必须在子 shell 里测。
  local output
  output="$(bash -c 'source "$1/lib/common.sh"; OKKK_DRY_RUN=1; run false' _ "$ROOT")"
  [[ "$output" == *"[dry-run]"* ]]
}

@test "block_write replaces only its managed block and backs up the original" {
  OKKK_DRY_RUN=0
  export BACKUP_DIR="$BATS_TEST_TMPDIR/backups"
  tmp="$BATS_TEST_TMPDIR/service.conf"
  printf 'manual-line\n# BEGIN okkk:managed\nold\n# END okkk:managed\n' > "$tmp"
  chmod 0640 "$tmp"
  block_write "$tmp" "managed" "new-value"
  [ "$(grep -c '^# BEGIN okkk:managed$' "$tmp")" -eq 1 ]
  grep -q '^manual-line$' "$tmp"
  grep -q '^new-value$' "$tmp"
  [ "$(stat -c '%a' "$tmp")" = "640" ]
  [ -n "$(find "$BACKUP_DIR" -type f -name 'service.conf.*' -print -quit)" ]
}

@test "block_remove removes only the selected managed block" {
  OKKK_DRY_RUN=0
  export BACKUP_DIR="$BATS_TEST_TMPDIR/backups-remove"
  tmp="$BATS_TEST_TMPDIR/fstab"
  printf 'manual-entry\n# BEGIN okkk:swap\n/swapfile none swap sw 0 0\n# END okkk:swap\nother-entry\n' > "$tmp"
  block_remove "$tmp" swap
  grep -q '^manual-entry$' "$tmp"
  grep -q '^other-entry$' "$tmp"
  ! grep -q '^# BEGIN okkk:swap$' "$tmp"
}
