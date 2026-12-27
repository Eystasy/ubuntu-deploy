#!/usr/bin/env bash
set -Eeuo pipefail

fw_allow() {
  local port_proto="$1" module="${2:-manual}" port proto start end
  [[ "$port_proto" == */* ]] || {
    log_err "端口格式应为 PORT/PROTO: $port_proto"
    return 2
  }
  port="${port_proto%/*}"
  proto="${port_proto##*/}"
  [[ "$module" =~ ^[a-zA-Z0-9_.-]+$ ]] || {
    log_err "非法防火墙规则备注: $module"
    return 2
  }
  if [[ "$port" == *:* ]]; then
    start="${port%%:*}"
    end="${port##*:}"
    if ! valid_port "$start" || ! valid_port "$end" || ((10#$start > 10#$end)); then
      log_err "非法端口范围: $port"
      return 2
    fi
  elif ! valid_port "$port"; then
    log_err "非法端口: $port"
    return 2
  fi
  [[ "$proto" == tcp || "$proto" == udp ]] || {
    log_err "协议仅支持 tcp/udp"
    return 2
  }
  if [[ "$OKKK_DRY_RUN" == 1 ]] || command -v ufw >/dev/null 2>&1; then
    run ufw allow "$port/$proto" comment "okkk:$module"
  else
    log_warn "ufw 尚未安装；记录需要放行的端口：$port/$proto ($module)"
  fi
}

fw_revoke() {
  local port_proto="$1" module="${2:-manual}" port proto start end
  [[ "$port_proto" == */* ]] || return 2
  port="${port_proto%/*}"
  proto="${port_proto##*/}"
  [[ "$proto" == tcp || "$proto" == udp ]] || return 2
  if [[ "$port" == *:* ]]; then
    start="${port%%:*}"
    end="${port##*:}"
    valid_port "$start" && valid_port "$end" && ((10#$start <= 10#$end)) || return 2
  else
    valid_port "$port" || return 2
  fi
  if [[ "$OKKK_DRY_RUN" != 1 ]] && ! command -v ufw >/dev/null 2>&1; then return 0; fi
  run ufw --force delete allow "$port/$proto" comment "okkk:$module"
}
