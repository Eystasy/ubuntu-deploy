#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail

# shellcheck disable=SC2034
MOD_ID="trim"
MOD_NAME="服务器精简"
MOD_CATEGORY="core"
MOD_DEPS=()
MOD_MEM_MB=0
MOD_PORTS=""
MOD_MULTI=0
TRIM_UNITS=(fwupd.service fwupd-refresh.service fwupd-refresh.timer multipathd.service multipathd.socket udisks2.service ModemManager.service upower.service)
TRIM_STATE_FILE="${STATE_DIR:-/var/lib/okkk-deploy/state}/trim.list"

_trim_protected() {
  case "$1" in
    unattended-upgrades.service | qemu-guest-agent.service | ssh.service | sshd.service | polkit.service | cron.service | systemd-*.service) return 0 ;;
    *) return 1 ;;
  esac
}
_trim_unit_exists() { systemctl cat "$1" >/dev/null 2>&1; }

mod_installed() { [[ -s "$TRIM_STATE_FILE" ]]; }
mod_status() {
  if [[ -f "$TRIM_STATE_FILE" ]]; then cat "$TRIM_STATE_FILE"; else log_info "没有已精简服务记录。"; fi
}

mod_install() {
  local before after unit enabled active choice
  before="$(free -m | awk '$1 == "Mem:" {print $7}')"
  local -a selected=()
  for unit in "${TRIM_UNITS[@]}"; do
    _trim_protected "$unit" && continue
    _trim_unit_exists "$unit" || continue
    if [[ -f "$TRIM_STATE_FILE" ]] && grep -qF "$unit|" "$TRIM_STATE_FILE"; then
      continue
    fi
    enabled="$(systemctl is-enabled "$unit" 2>/dev/null || true)"
    [[ "$enabled" == masked ]] && continue
    choice="$(ask "停用并屏蔽 $unit？" "y")"
    [[ "$choice" == y || "$choice" == Y ]] && selected+=("$unit")
  done
  if ((${#selected[@]} == 0)); then
    if [[ -s "$TRIM_STATE_FILE" ]]; then
      log_info "已精简服务均已处理，无需重复操作。"
      state_set trim installed
    else
      log_info "没有选择要处理的服务。"
    fi
    return 0
  fi
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    for unit in "${selected[@]}"; do
      run systemctl disable --now "$unit"
      run systemctl mask "$unit"
    done
    log_info "dry-run 不写入 trim 状态文件。"
    return 0
  fi
  install -d -m 0700 "$(dirname "$TRIM_STATE_FILE")"
  touch "$TRIM_STATE_FILE"
  chmod 0600 "$TRIM_STATE_FILE"
  for unit in "${selected[@]}"; do
    _trim_protected "$unit" && {
      log_warn "保护服务跳过：$unit"
      continue
    }
    enabled="$(systemctl is-enabled "$unit" 2>/dev/null || true)"
    active="$(systemctl is-active "$unit" 2>/dev/null || true)"
    systemctl disable --now "$unit" >/dev/null 2>&1 || true
    systemctl mask "$unit"
    grep -qF "$unit|" "$TRIM_STATE_FILE" || printf '%s|%s|%s\n' "$unit" "$enabled" "$active" >>"$TRIM_STATE_FILE"
  done
  after="$(free -m | awk '$1 == "Mem:" {print $7}')"
  log_info "free -m 可用内存：${before:-未知} MiB → ${after:-未知} MiB（变化 $((${after:-0} - ${before:-0})) MiB；服务内存释放以实际观察为准）。"
  state_set trim installed
}

mod_uninstall() {
  [[ -f "$TRIM_STATE_FILE" ]] || {
    log_info "无精简记录，无需恢复。"
    state_set trim removed
    return 0
  }
  local unit enabled active
  while IFS='|' read -r unit enabled active; do
    [[ -n "$unit" ]] || continue
    _trim_protected "$unit" && {
      log_warn "保护服务跳过恢复操作：$unit"
      continue
    }
    if [[ "$OKKK_DRY_RUN" == 1 ]]; then
      log_info "将恢复 $unit（原 enabled=$enabled active=$active）"
      continue
    fi
    systemctl unmask "$unit" || log_warn "unmask $unit 失败，继续恢复其余服务。"
    case "$enabled" in enabled | enabled-runtime) systemctl enable "$unit" || log_warn "enable $unit 失败。" ;; esac
    if [[ "$active" == active ]]; then systemctl start "$unit" || log_warn "start $unit 失败。"; fi
  done <"$TRIM_STATE_FILE"
  if [[ "$OKKK_DRY_RUN" == 0 ]]; then mv "$TRIM_STATE_FILE" "${TRIM_STATE_FILE}.restored.$(date +%Y%m%d%H%M%S)"; fi
  state_set trim removed
}
