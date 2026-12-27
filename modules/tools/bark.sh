#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail
# shellcheck disable=SC2034
MOD_ID=bark
MOD_NAME='Bark 通知'
MOD_CATEGORY=tools
MOD_DEPS=()
MOD_MEM_MB=0
MOD_PORTS=''
MOD_MULTI=0

bark_send() {
  local message="$1" key="${BARK_KEY:-}" encoded
  [[ -n "$key" ]] || {
    log_warn 'Bark 未配置，跳过通知。'
    return 0
  }
  [[ "$message" != *$'\n'* ]] || message="${message//$'\n'/ }"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] POST https://api.day.app/<redacted-key> with redacted notification text\n'
    return 0
  fi
  command -v curl >/dev/null 2>&1 || {
    log_warn '缺少 curl，无法发送 Bark 通知。'
    return 1
  }
  encoded="$(python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$message")"
  # Key 经 curl 配置 stdin 传入，不进 argv（ps 可见）。
  printf 'url = "https://api.day.app/%s/okkk-deploy/%s"\n' "$key" "$encoded" |
    curl -fsS --connect-timeout 5 --max-time 15 -K - >/dev/null
}
mod_install() {
  local key
  if [[ "$OKKK_DRY_RUN" == 1 && -z "${BARK_KEY:-}" ]]; then
    printf '[dry-run] prompt for Bark device key; store it in protected config.env and credentials; send test notification\n'
    return
  fi
  if [[ -z "${BARK_KEY:-}" ]]; then
    if [[ "${OKKK_YES:-0}" == 1 ]]; then key=""; else
      read -r -s -p '请输入 Bark 设备密钥（输入不回显）: ' key
      printf '\n'
    fi
  else key="$BARK_KEY"; fi
  [[ "$key" =~ ^[A-Za-z0-9_-]{8,160}$ ]] || die 'Bark Key 格式不正确。'
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] store BARK_KEY in protected config.env and credentials; send test notification\n'
    return
  fi
  local cfg="${CONFIG_FILE:-/etc/okkk-deploy/config.env}" tmp
  install -d -m 0700 "$(dirname "$cfg")"
  touch "$cfg"
  chmod 0600 "$cfg"
  tmp="$(mktemp "$(dirname "$cfg")/.config.XXXXXX")"
  grep -v '^BARK_KEY=' "$cfg" >"$tmp" || true
  printf 'BARK_KEY=%q\n' "$key" >>"$tmp"
  chmod 0600 "$tmp"
  mv -f "$tmp" "$cfg"
  BARK_KEY="$key"
  cred_save bark BARK_KEY "$key"
  state_set bark installed
  bark_send 'Bark 通知配置成功'
  log_info 'Bark 测试通知已发送。'
}
mod_status() { [[ -n "${BARK_KEY:-}" ]] && printf 'Bark: configured\n' || printf 'Bark: not-configured\n'; }
mod_uninstall() {
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] remove BARK_KEY from config and credentials; preserve unrelated settings\n'
    return
  fi
  local cfg="${CONFIG_FILE:-/etc/okkk-deploy/config.env}" tmp
  if [[ -f "$cfg" ]]; then
    tmp="$(mktemp "$(dirname "$cfg")/.config.XXXXXX")"
    grep -v '^BARK_KEY=' "$cfg" >"$tmp" || true
    chmod 0600 "$tmp"
    mv "$tmp" "$cfg"
  fi
  cred_remove bark BARK_KEY
  state_set bark removed
  log_info 'Bark 配置已移除。'
}
