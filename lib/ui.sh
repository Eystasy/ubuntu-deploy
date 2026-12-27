#!/usr/bin/env bash
set -Eeuo pipefail

# 所有菜单项都有编号：组号 + 序号。okk 82 与进入菜单依次输入 8、2 等价。
MENU_GROUPS=("一键部署" "服务器优化" "运行环境" "网站管理" "代理节点" "应用" "运维工具" "系统维护" "状态与模块")
MENU_ITEMS=(
  "11:配置向导（域名 / 账号密码 / 组件）" "12:直接编辑配置文件" "13:部署前检查" "14:开始一键部署" "15:查看部署结果与账号"
  "21:Swap" "22:服务器精简" "23:基础环境" "24:依次执行 21→22→23"
  "31:PHP-FPM + MariaDB" "32:Caddy" "33:Docker"
  "41:添加 WordPress" "42:添加 Typecho" "43:站点列表" "44:下线站点（保留数据）" "45:重新上线站点"
  "51:3x-ui + Reality" "52:Hysteria2" "53:WARP（本地代理）" "54:查看节点链接与账号"
  "61:哪吒面板" "62:Uptime Kuma" "63:Vaultwarden" "64:Memos" "65:linkding" "66:安装以上全部" "67:关闭 Vaultwarden 注册" "68:开启 Vaultwarden 注册"
  "71:安装每日备份任务" "72:立即备份（本机）" "73:从本机备份目录恢复" "74:SSH 密钥登录加固" "75:回滚 SSH 加固" "76:Bark 通知"
  "81:一键检测" "82:一键备份（整机迁移包）" "83:一键清理" "84:查看失败的服务" "85:查看容器" "86:查看磁盘" "87:查看服务日志" "88:一键还原" "89:重启服务"
  "91:模块状态" "92:健康检查" "93:查看凭据" "94:应放行的端口" "95:更新全部应用" "96:更新单个模块" "97:卸载模块"
)
MENU_MODULES=(swap trim base caddy php-mariadb docker xui hysteria2 warp nezha kuma vaultwarden memos linkding backup ssh-hardening bark)

menu_group() {
  local group="$1" item choice
  while true; do
    printf '\n[%s] %s\n' "$group" "${MENU_GROUPS[group - 1]}"
    for item in "${MENU_ITEMS[@]}"; do
      [[ "${item:0:1}" != "$group" ]] || printf '  %s) %s\n' "${item:1:1}" "${item#*:}"
    done
    printf '  0) 返回\n'
    choice="$(ask "请选择" "0")"
    [[ "$choice" != 0 ]] || return 0
    menu_code "$group$choice"
    [[ "${OKKK_YES:-0}" != 1 ]] || return 0
  done
}

main_menu() {
  local i choice
  while true; do
    printf '\nokkk-deploy v1.2.0\n'
    for i in "${!MENU_GROUPS[@]}"; do printf '  %d) %s\n' "$((i + 1))" "${MENU_GROUPS[i]}"; done
    printf '  0) 退出\n'
    choice="$(ask "请选择" "0")"
    case "$choice" in
      0) return 0 ;;
      [1-9]) menu_group "$choice" ;;
      [1-9][1-9]) menu_code "$choice" ;;
      *) log_warn "无效选项。" ;;
    esac
    [[ "${OKKK_YES:-0}" != 1 ]] || return 0
  done
}

# 从编号列表里选一项，输出所选内容。
menu_pick() {
  local i n
  (($#)) || {
    log_warn "没有可选项。"
    return 1
  }
  for ((i = 1; i <= $#; i++)); do printf '  %d) %s\n' "$i" "${!i}" >&2; done
  n="$(ask "请输入序号（0 取消）" "0")"
  [[ "$n" =~ ^[1-9][0-9]*$ ]] && ((n <= $#)) || return 1
  printf '%s' "${!n}"
}
menu_site_names() {
  local f
  for f in "$REGISTRY_DIR"/*.env; do
    [[ ! -f "$f" ]] || basename "$f" .env
  done
}

menu_add_site() {
  local type="$1" name domain email
  name="$(ask "实例名（如 blog）" "blog")"
  domain="$(ask "域名" "${BASE_DOMAIN:+$name.$BASE_DOMAIN}")"
  email="$(ask "管理员邮箱" "${SITE_ADMIN_EMAIL:-${ACME_EMAIL:-admin@$domain}}")"
  okk_sub site add --type "$type" --name "$name" --domain "$domain" --email "$email"
}

# 执行编号对应的动作；失败只提示，不退出菜单。
menu_code() {
  local code="$1"
  [[ "$code" != [1-9] ]] || {
    menu_group "$code"
    return 0
  }
  menu_action "$code" || log_warn "操作未完成（编号 $code）。"
}

menu_action() {
  local m name rc=0
  local -a names=()
  case "$1" in
    11) deploy_wizard ;;
    12)
      deploy_init_config
      "${EDITOR:-nano}" "$CONFIG_FILE"
      ;;
    13) okk_sub check ;;
    14) deploy_run "" ;;
    15) deploy_report ;;
    21) run_module swap ;;
    22) run_module trim ;;
    23) run_module base ;;
    24)
      for m in swap trim base; do run_module "$m" || rc=1; done
      return "$rc"
      ;;
    31) run_module php-mariadb ;;
    32) run_module caddy ;;
    33) run_module docker ;;
    41) menu_add_site wordpress ;;
    42) menu_add_site typecho ;;
    43) okk_sub site list ;;
    44 | 45)
      mapfile -t names < <(menu_site_names)
      name="$(menu_pick "${names[@]}")" || return 0
      if [[ "$1" == 44 ]]; then okk_sub site remove "$name"; else okk_sub site enable "$name"; fi
      ;;
    51) run_module xui ;;
    52) run_module hysteria2 ;;
    53) run_module warp ;;
    54)
      cred_show xui-reality
      cred_show hysteria2
      cred_show xui
      deploy_hy2_link
      ;;
    61) run_module nezha ;;
    62) run_module kuma ;;
    63) run_module vaultwarden ;;
    64) run_module memos ;;
    65) run_module linkding ;;
    66)
      for m in nezha kuma vaultwarden memos linkding; do run_module "$m" || rc=1; done
      return "$rc"
      ;;
    67) okk_sub vaultwarden signups off ;;
    68) okk_sub vaultwarden signups on ;;
    71) run_module backup ;;
    72) okk_sub backup run ;;
    73)
      name="$(ask "备份目录" "")"
      [[ -z "$name" ]] || okk_sub backup restore "$name"
      ;;
    74) run_module ssh-hardening ;;
    75) okk_sub ssh-hardening rollback ;;
    76) run_module bark ;;
    81) maintain detect ;;
    82) maintain backup ;;
    83) maintain clean ;;
    84) maintain failed ;;
    85) maintain docker ;;
    86) maintain disk ;;
    87) maintain logs ;;
    88) maintain restore ;;
    89) maintain restart ;;
    91) okk_sub status ;;
    92) okk_sub doctor ;;
    93) cred_show "" ;;
    94) show_ports ;;
    95) okk_sub update ;;
    96 | 97)
      name="$(menu_pick "${MENU_MODULES[@]}")" || return 0
      if [[ "$1" == 96 ]]; then run_module "$name" update; else run_module "$name" uninstall; fi
      ;;
    *) log_warn "无效编号：$1" ;;
  esac
}

# 系统维护：对应《VPS 维护手册》。检测/备份/清理/还原由 modules/tools/vps.sh 完成。
maintain() {
  local action="${1:-}" unit
  if [[ -z "$action" ]]; then
    menu_group 8
    return
  fi
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] maintain %s\n' "$action"
    return 0
  fi
  case "$action" in
    detect | backup | clean | restore) bash "$ROOT_DIR/modules/tools/vps.sh" "$action" ;;
    failed) systemctl --failed --no-pager ;;
    docker) docker ps ;;
    disk) df -h / ;;
    logs | restart)
      unit="$(ask "服务名（如 caddy、hysteria-server、x-ui）" "")"
      [[ "$unit" =~ ^[A-Za-z0-9_.@-]+$ ]] || return 1
      if [[ "$action" == logs ]]; then journalctl -u "$unit" -n 50 --no-pager; else systemctl restart "$unit" && systemctl is-active "$unit"; fi
      ;;
    *) die "用法: okk maintain detect|backup|clean|restore|failed|docker|disk|logs|restart" ;;
  esac
}
