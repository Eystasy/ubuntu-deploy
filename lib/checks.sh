#!/usr/bin/env bash
set -Eeuo pipefail

check_root() {
  [[ "${EUID}" -eq 0 ]] || {
    log_warn "建议以 root 执行安装操作。"
    return 1
  }
}
check_bash_version() {
  ((BASH_VERSINFO[0] >= 5)) || die "需要 Bash 5 或更高版本。"
}
check_systemd() {
  [[ -d /run/systemd/system ]] || {
    log_warn "未检测到 systemd；v1 不支持该环境。"
    return 1
  }
}
check_disk_space() {
  local avail
  avail="$(df -Pk / | awk 'NR==2 {print $4}')"
  if [[ "$avail" =~ ^[0-9]+$ ]] && ((avail < 1048576)); then
    log_warn "根分区可用空间低于 1 GiB。"
    return 1
  fi
  log_info "磁盘空间检查通过。"
}
