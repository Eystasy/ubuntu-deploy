#!/usr/bin/env bash
set -Eeuo pipefail

# 所有菜单项都有编号：组号 + 序号。okk 82 与进入菜单依次输入 8、2 等价。
MENU_GROUPS=("一键部署" "服务器优化" "运行环境" "网站管理" "代理节点" "应用" "运维工具" "系统维护" "状态与模块")
MENU_ITEMS=(
  "11:配置向导（域名 / 账号密码 / 组件）" "12:直接编辑配置文件" "13:部署前检查" "14:安装（完整 / 不含 Docker / 自定义）" "15:查看部署结果与账号"
  "21:Swap" "22:服务器精简" "23:基础环境" "24:依次执行 21→22→23"
  "31:PHP-FPM + MariaDB" "32:Caddy" "33:Docker"
  "41:添加 WordPress" "42:添加 Typecho" "43:站点列表" "44:下线站点（保留数据）" "45:重新上线站点" "46:环境检测页（check 子域名）"
  "51:3x-ui 面板 + 默认节点（Reality / VMess）" "52:Hysteria2" "53:WARP（本地代理）" "54:查看节点链接与账号" "55:添加节点（VMess / VLESS / Trojan / SS2022）" "56:magpie AI 网关（ai 子域名）"
  "61:哪吒面板" "62:Uptime Kuma" "63:Vaultwarden" "64:Memos" "65:linkding" "66:安装以上全部" "67:Vaultwarden 注册开关" "68:New API（api 子域名）" "69:Notes 备忘录（ns 子域名）"
  "71:安装每日备份任务" "72:立即备份（本机）" "73:从本机备份目录恢复" "74:SSH 密钥登录加固" "75:回滚 SSH 加固" "76:Bark 通知"
  "81:一键检测" "82:一键备份（整机迁移包）" "83:一键清理" "84:查看失败的服务" "85:查看容器" "86:查看磁盘" "87:查看服务日志" "88:一键还原" "89:重启服务"
  "91:模块状态" "92:健康检查" "93:查看凭据" "94:应放行的端口" "95:更新全部应用" "96:更新单个模块" "97:卸载模块" "98:流量统计（今日 / 本月）"
)
MENU_MODULES=(swap trim base caddy php-mariadb docker xui hysteria2 warp nezha kuma vaultwarden memos linkding newapi notes magpie checkpage backup ssh-hardening bark)

# 大字横幅。
show_banner() {
  local color="" reset=""
  if [[ -t 1 ]]; then color=$'\033[1;36m' reset=$'\033[0m'; fi
  printf '\n%s' "$color"
  cat <<'BANNER'
   ____    _  __   _  __   _  __
  / __ \  | |/ /  | |/ /  | |/ /
 | |  | | | ' /   | ' /   | ' /
 | |  | | |  <    |  <    |  <
 | |__| | | . \   | . \   | . \
  \____/  |_|\_\  |_|\_\  |_|\_\
BANNER
  printf '%s\n  欢迎使用 OKKK 一键部署 · Ubuntu 部署和维护系统 v1.4.0\n' "$reset"
}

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
  local i choice rc
  show_banner
  # 首次交互运行：先建环境配置，再选安装方式。
  if [[ -z "${BASE_DOMAIN:-}" && -t 0 && "${OKKK_YES:-0}" != 1 && "${OKKK_DRY_RUN:-0}" != 1 && "${EUID}" -eq 0 ]]; then
    deploy_welcome || return 0
    rc=0
    deploy_install_menu || rc=$?
    ((rc != 2)) || return 0
  fi
  while true; do
    printf '\n========== OKKK 一键部署 · 主菜单 ==========\n'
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

menu_add_nodes() {
  local input n
  local -a kinds=(reality vmess vless-ws trojan ss2022) picked=()
  printf '  1) VLESS + Reality\n  2) VMess + WS + TLS\n  3) VLESS + WS + TLS\n  4) Trojan + TLS\n  5) Shadowsocks 2022\n'
  input="$(ask "输入序号，可多选（如 2 4），0 取消" "1 2")"
  for n in ${input//,/ }; do
    [[ "$n" != 0 ]] || return 0
    [[ "$n" =~ ^[1-5]$ ]] || {
      log_warn "无效序号：$n"
      return 1
    }
    picked+=("${kinds[n - 1]}")
  done
  ((${#picked[@]})) || return 0
  okk_sub nodes "${picked[@]}"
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
    14)
      if [[ "${OKKK_YES:-0}" == 1 || "${OKKK_DRY_RUN:-0}" == 1 ]]; then
        deploy_run ""
      else
        [[ -n "${BASE_DOMAIN:-}" ]] || deploy_welcome || return 0
        deploy_install_menu || true
      fi
      ;;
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
    46) run_module checkpage ;;
    51) run_module xui ;;
    52) run_module hysteria2 ;;
    53) run_module warp ;;
    54)
      for m in xui-reality xui-vmess xui-vless-ws xui-trojan xui-ss2022 hysteria2 xui; do cred_show "$m"; done
      deploy_hy2_link
      ;;
    55) menu_add_nodes ;;
    61) run_module nezha ;;
    62) run_module kuma ;;
    63) run_module vaultwarden ;;
    64) run_module memos ;;
    65) run_module linkding ;;
    66)
      for m in nezha kuma vaultwarden memos linkding; do run_module "$m" || rc=1; done
      return "$rc"
      ;;
    67)
      name="$(ask "公开注册 on=开启 / off=关闭" "off")"
      okk_sub vaultwarden signups "$name"
      ;;
    56) run_module magpie ;;
    68) run_module newapi ;;
    69) run_module notes ;;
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
    93) creds_view "" ;;
    94) show_ports ;;
    98) show_traffic ;;
    95) okk_sub update ;;
    96 | 97)
      name="$(menu_pick "${MENU_MODULES[@]}")" || return 0
      if [[ "$1" == 96 ]]; then run_module "$name" update; else run_module "$name" uninstall; fi
      ;;
    *) log_warn "无效编号：$1" ;;
  esac
}

show_traffic() {
  if ! command -v vnstat >/dev/null 2>&1; then
    log_warn "未安装 vnstat，请先运行 okk 23。"
    return 1
  fi
  vnstat -d 7
  vnstat -m 6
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
