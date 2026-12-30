#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail
# shellcheck disable=SC2034
MOD_ID=vnstat
MOD_NAME='vnStat 流量统计'
MOD_CATEGORY=apps
MOD_DEPS=()
MOD_MEM_MB=0
MOD_PORTS=''
MOD_MULTI=0

_vnstat_report() {
  vnstat -d 7 || true
  vnstat -m 6 || true
}

mod_install() {
  if ! command -v vnstat >/dev/null 2>&1; then
    apt_update
    run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends vnstat
  fi
  run systemctl enable --now vnstat
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then return 0; fi
  state_set vnstat installed
  _vnstat_report
  log_info '流量从安装时开始统计；刚装完没有数据属正常。'
}
mod_status() {
  if command -v vnstat >/dev/null 2>&1; then _vnstat_report; else log_info 'vnStat 未安装。'; fi
}
mod_update() {
  apt_update
  run env DEBIAN_FRONTEND=noninteractive apt-get install -y --only-upgrade vnstat
}
mod_uninstall() {
  run apt-get remove -y vnstat
  if [[ "$OKKK_DRY_RUN" != 1 ]]; then state_set vnstat removed; fi
}
