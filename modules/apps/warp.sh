#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail

MOD_ID="warp"
MOD_NAME="Cloudflare WARP（本地代理模式）"
# warp-svc 长时间运行内存会持续增长，用定时检查 + cgroup 上限兜底。
WARP_SYSTEMD_DIR="${WARP_SYSTEMD_DIR:-/etc/systemd/system}"
WARP_GUARD_BIN="${WARP_GUARD_BIN:-/usr/local/bin/okkk-warp-guard}"

warp_guard_install() {
  local limit="${WARP_MEM_LIMIT_MB:-300}" max
  valid_int_range "$limit" 100 4096 || die "WARP_MEM_LIMIT_MB 必须为 100–4096。"
  max=$((limit * 2))
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] install warp-svc memory guard: restart above %sMB (checked every 5 min), MemoryMax=%sM\n' "$limit" "$max"
    return 0
  fi
  install -d -m 0755 "$WARP_SYSTEMD_DIR/warp-svc.service.d" "$(dirname "$WARP_GUARD_BIN")"
  cat >"$WARP_SYSTEMD_DIR/warp-svc.service.d/okkk-memory.conf" <<UNIT
# Managed by okkk-deploy
[Service]
Restart=always
RestartSec=5
MemoryAccounting=yes
MemoryMax=${max}M
UNIT
  cat >"$WARP_GUARD_BIN" <<'GUARD'
#!/usr/bin/env bash
# Managed by okkk-deploy: warp-svc 占用（内存 + swap）超过阈值时重启并重连。
set -u
limit_mb="${1:-300}"
port="${2:-40000}"
pid="$(systemctl show -p MainPID --value warp-svc 2>/dev/null)"
[[ "$pid" =~ ^[1-9][0-9]*$ ]] || exit 0
used_kb="$(awk '/^(VmRSS|VmSwap):/ {s += $2} END {print s + 0}' "${PROC_ROOT:-/proc}/$pid/status" 2>/dev/null)"
((${used_kb:-0} > limit_mb * 1024)) || exit 0
echo "warp-svc 占用 $((used_kb / 1024))MB，超过 ${limit_mb}MB，重启。"
systemctl restart warp-svc || exit 1
for _ in 1 2 3 4 5 6; do
  sleep "${GUARD_WAIT:-5}"
  # 必须确认处于 proxy 模式才连接，全局模式会接管路由导致 SSH 断开。
  if warp-cli --accept-tos mode proxy >/dev/null 2>&1; then
    warp-cli --accept-tos proxy port "$port" >/dev/null 2>&1
    warp-cli --accept-tos connect && exit 0
  fi
done
echo "warp-svc 重启后未能重连。" >&2
exit 1
GUARD
  chmod 0755 "$WARP_GUARD_BIN"
  cat >"$WARP_SYSTEMD_DIR/okkk-warp-guard.service" <<UNIT
# Managed by okkk-deploy
[Unit]
Description=okkk warp-svc memory guard
[Service]
Type=oneshot
ExecStart=$WARP_GUARD_BIN $limit ${WARP_PORT:-40000}
UNIT
  cat >"$WARP_SYSTEMD_DIR/okkk-warp-guard.timer" <<'UNIT'
# Managed by okkk-deploy
[Unit]
Description=Check warp-svc memory every 5 minutes
[Timer]
OnBootSec=5min
OnUnitActiveSec=5min
[Install]
WantedBy=timers.target
UNIT
  systemctl daemon-reload
  systemctl enable --now okkk-warp-guard.timer
  # 让新的内存上限立即生效。
  systemctl restart warp-svc
  log_info "已启用 WARP 内存守护：超过 ${limit}MB 自动重启（每 5 分钟检查）。"
}

mod_status() {
  if command -v warp-cli >/dev/null 2>&1; then
    warp-cli --accept-tos status 2>/dev/null || true
    printf '内存（字节）：%s\n' "$(systemctl show -p MemoryCurrent --value warp-svc 2>/dev/null || true)"
    systemctl is-active okkk-warp-guard.timer 2>/dev/null || true
  else printf 'WARP: not installed\n'; fi
}

mod_install() {
  local port="${WARP_PORT:-40000}" key=/usr/share/keyrings/cloudflare-warp-archive-keyring.gpg
  local list=/etc/apt/sources.list.d/cloudflare-client.list codename tmp
  valid_int_range "$port" 1024 65535 || die "WARP_PORT 必须为 1024–65535。"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] install cloudflare-warp; register; mode proxy; port %s; connect\n' "$port"
    warp_guard_install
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
  warp_guard_install
  sleep 3
  warp-cli --accept-tos registration show >/dev/null 2>&1 || warp-cli --accept-tos registration new
  # 必须先切到 proxy 模式再连接：全局模式会接管路由，可能断开 SSH。
  warp-cli --accept-tos mode proxy || die "无法切换到 proxy 模式，为避免断开 SSH，不执行连接。"
  warp-cli --accept-tos proxy port "$port"
  warp-cli --accept-tos connect
  state_set warp installed
  log_info "WARP 本地代理：127.0.0.1:${port}"
}

# 老用户：okk update warp 只补装内存守护并重连。
mod_update() {
  [[ "$OKKK_DRY_RUN" == 1 ]] || command -v warp-cli >/dev/null 2>&1 || die "WARP 尚未安装。"
  mod_install
}

mod_uninstall() {
  run systemctl disable --now okkk-warp-guard.timer || true
  run rm -f "$WARP_SYSTEMD_DIR/okkk-warp-guard.timer" "$WARP_SYSTEMD_DIR/okkk-warp-guard.service" \
    "$WARP_SYSTEMD_DIR/warp-svc.service.d/okkk-memory.conf" "$WARP_GUARD_BIN"
  run systemctl daemon-reload || true
  run warp-cli --accept-tos disconnect || true
  run systemctl disable --now warp-svc
  state_set warp removed
}
