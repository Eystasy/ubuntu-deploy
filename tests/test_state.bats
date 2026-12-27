#!/usr/bin/env bats

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  source "$ROOT/lib/state.sh"
  export STATE_DIR="$BATS_TEST_TMPDIR/state"
  OKKK_DRY_RUN=0
}

@test "state round trip" {
  state_set "sample" "installed"
  [ "$(state_get sample)" = "installed" ]
}

@test "unknown state returns not-installed" {
  [ "$(state_get missing)" = "not-installed" ]
}
