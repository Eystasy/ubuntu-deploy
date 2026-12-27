#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail

MOD_ID="warp"
MOD_NAME="Cloudflare WARP（本地代理模式）"

mod_status() {
  if command -v warp-cli >/dev/null 2>&1; then
    warp-cli --accept-tos status 2>/dev/null || true
  else printf 'WARP: not installed\n'; fi
}

mod_install() {
  local port="${WARP_PORT:-40000}" key=/usr/share/keyrings/cloudflare-warp-archive-keyring.gpg
  local list=/etc/apt/sources.list.d/cloudflare-client.list codename tmp
  valid_int_range "$port" 1024 65535 || die "WARP_PORT 必须为 1024–65535。"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] install cloudflare-warp; register; mode proxy; port %s; connect\n' "$port"
    state_set warp installed
    return 0
  fi
  if ! command -v warp-cli >/dev/null 2>&1; then
    apt_update
    DEBIAN_FRONTEND=noninteractive apt-get install -y curl gnupg ca-certificates
    tmp="$(mktemp)"
    curl -fsSL --proto '=https' https://pkg.cloudflareclient.com/pubkey.gpg | gpg --batch --yes --dearmor -o "$tmp"
    install -m 0644 "$tmp" "$key"
    rm -f "$tmp"
    codename="$(. /etc/os-release && printf '%s' "$VERSION_CODENAME")"
    printf 'deb [signed-by=%s] https://pkg.cloudflareclient.com/ %s main\n' "$key" "$codename" >"$list"
    apt_update
    DEBIAN_FRONTEND=noninteractive apt-get install -y cloudflare-warp
  fi
  systemctl enable --now warp-svc
  sleep 3
  warp-cli --accept-tos registration show >/dev/null 2>&1 || warp-cli --accept-tos registration new
  # 必须先切到 proxy 模式再连接：全局模式会接管路由，可能断开 SSH。
  warp-cli --accept-tos mode proxy || die "无法切换到 proxy 模式，为避免断开 SSH，不执行连接。"
  warp-cli --accept-tos proxy port "$port"
  warp-cli --accept-tos connect
  state_set warp installed
  log_info "WARP 本地代理：127.0.0.1:${port}"
}

mod_uninstall() {
  run warp-cli --accept-tos disconnect || true
  run systemctl disable --now warp-svc
  state_set warp removed
}
