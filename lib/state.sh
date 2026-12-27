#!/usr/bin/env bash
set -Eeuo pipefail

state_set() {
  local module="$1" status="$2" dir="${STATE_DIR:-/var/lib/okkk-deploy/state}"
  [[ "$module" =~ ^[a-zA-Z0-9_.-]+$ ]] || {
    echo "非法模块 ID" >&2
    return 2
  }
  [[ "$status" == installed || "$status" == failed || "$status" == removed ]] || {
    echo "非法状态: $status" >&2
    return 2
  }
  if [[ "${OKKK_DRY_RUN:-0}" == 1 ]]; then
    printf '[dry-run] state %s=%s\n' "$module" "$status"
    return 0
  fi
  install -d -m 0700 "$dir"
  printf '%s\n' "$status" >"$dir/$module.state"
  chmod 0600 "$dir/$module.state"
}
state_get() {
  local module="$1"
  [[ "$module" =~ ^[a-zA-Z0-9_.-]+$ ]] || {
    echo "非法模块 ID" >&2
    return 2
  }
  local file="${STATE_DIR:-/var/lib/okkk-deploy/state}/$module.state"
  if [[ -f "$file" ]]; then cat "$file"; else printf 'not-installed\n'; fi
}
