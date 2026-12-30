#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail

# shellcheck disable=SC2034
MOD_ID="base"
MOD_NAME="基础环境"
MOD_CATEGORY="core"
MOD_DEPS=()
MOD_MEM_MB=0
MOD_PORTS=""
MOD_MULTI=0
BASE_PACKAGES=(curl wget nano unzip tar gnupg ca-certificates lsb-release ufw fail2ban sqlite3 htop dnsutils openssl cron nftables vnstat)

# 输出所有 SSH 端口（每行一个）：配置值、实际监听值、当前会话端口。漏一个都可能锁死。
_base_ssh_ports() {
  local ports
  ports="$(
    {
      if command -v sshd >/dev/null 2>&1; then
        sshd -T 2>/dev/null | awk '$1 == "port" {print $2}'
      fi
      if command -v ss >/dev/null 2>&1; then
        # 排除回环地址：X11 转发的监听也属于 sshd。
        ss -Htlnp 2>/dev/null | awk '/"sshd"/ && $4 !~ /^(127\.|\[::1\])/ {n = split($4, a, ":"); print a[n]}'
      fi
      awk '{print $4}' <<<"${SSH_CONNECTION:-}"
    } | grep -E '^[0-9]+$' | sort -un
  )" || true
  printf '%s\n' "${ports:-22}"
}

# base 之前装过的模块，当时 ufw 可能还不存在，启用防火墙前补放行。
_base_allow_installed() {
  local dir="${STATE_DIR:-/var/lib/okkk-deploy/state}" p
  if [[ "$(state_get caddy)" == installed ]]; then
    for p in 80/tcp 443/tcp 443/udp; do fw_allow "$p" caddy; done
  fi
  if [[ "$(state_get xui)" == installed ]]; then
    p="$(
      XUI_SAVED_REALITY_PORT=""
      # shellcheck source=/dev/null
      [[ ! -r "$dir/xui.env" ]] || source "$dir/xui.env"
      printf '%s' "${XUI_SAVED_REALITY_PORT:-4443}"
    )"
    valid_port "$p" && fw_allow "$p/tcp" xui
    if [[ -r "$dir/xui-nodes.ports" ]]; then
      local node_port
      while IFS= read -r node_port; do fw_allow "$node_port" xui; done <"$dir/xui-nodes.ports"
    fi
  fi
  if [[ "$(state_get hysteria2)" == installed ]]; then
    p="$(
      HY2_SAVED_PORT="" HY2_SAVED_HOP_START="" HY2_SAVED_HOP_END=""
      # shellcheck source=/dev/null
      [[ ! -r "$dir/hysteria2.env" ]] || source "$dir/hysteria2.env"
      printf '%s %s:%s' "${HY2_SAVED_PORT:-8443}" "${HY2_SAVED_HOP_START:-20000}" "${HY2_SAVED_HOP_END:-40000}"
    )"
    fw_allow "${p% *}/udp" hysteria2
    fw_allow "${p#* }/udp" hysteria2
  fi
}
_base_ssh_port() { _base_ssh_ports | head -n1; }

mod_installed() {
  local s
  s="$(state_get base)"
  [[ "$s" == installed ]]
}
mod_status() {
  ufw status verbose 2>/dev/null || true
  systemctl is-active fail2ban 2>/dev/null || true
}

mod_install() {
  local timezone ssh_port
  timezone="${TIMEZONE:-Asia/Singapore}"
  ssh_port="$(_base_ssh_ports | paste -sd, -)"
  command -v apt-get >/dev/null 2>&1 || {
    log_err "此模块仅支持 apt 系统（Ubuntu 24.04 基准）。"
    return 1
  }
  log_info "将安装基础工具：${BASE_PACKAGES[*]}"
  apt_update
  # 一键部署（--yes）时保持默认“否”。
  if [[ "${OKKK_YES:-0}" != 1 ]] && yesno "是否执行 apt full-upgrade（升级全部软件包，耗时较长）？" n; then run env DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Options::=--force-confold full-upgrade; fi
  run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${BASE_PACKAGES[@]}"
  if command -v timedatectl >/dev/null 2>&1; then run timedatectl set-timezone "$timezone"; fi

  if [[ -e /etc/sysctl.d/99-okkk-network.conf ]] && ! grep -q '^# Managed by okkk-deploy$' /etc/sysctl.d/99-okkk-network.conf; then
    log_err "拒绝覆盖非 okkk 管理的配置：/etc/sysctl.d/99-okkk-network.conf"
    return 1
  fi
  backup_file /etc/sysctl.d/99-okkk-network.conf
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    log_info "写入 BBR、fq 与 UDP 缓冲区配置。"
  else
    install -d -m 0755 /etc/sysctl.d
    cat >/etc/sysctl.d/99-okkk-network.conf <<'SYSCTL'
# Managed by okkk-deploy
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
SYSCTL
    chmod 0644 /etc/sysctl.d/99-okkk-network.conf
  fi
  run sysctl --system || log_warn "部分内核参数在此机器上无法应用。"

  if [[ -e /etc/fail2ban/jail.d/99-okkk-sshd.local ]] && ! grep -q '^# Managed by okkk-deploy$' /etc/fail2ban/jail.d/99-okkk-sshd.local; then
    log_err "拒绝覆盖非 okkk 管理的配置：/etc/fail2ban/jail.d/99-okkk-sshd.local"
    return 1
  fi
  backup_file /etc/fail2ban/jail.d/99-okkk-sshd.local
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    log_info "配置 fail2ban sshd jail（端口 $ssh_port，1h/10m/5，systemd backend）。"
  else
    install -d -m 0755 /etc/fail2ban/jail.d
    cat >/etc/fail2ban/jail.d/99-okkk-sshd.local <<'FAIL2BAN'
# Managed by okkk-deploy
[DEFAULT]
bantime = 1h
findtime = 10m
maxretry = 5

[sshd]
enabled = true
backend = systemd
FAIL2BAN
    printf 'port = %s\n' "$ssh_port" >>/etc/fail2ban/jail.d/99-okkk-sshd.local
    chmod 0644 /etc/fail2ban/jail.d/99-okkk-sshd.local
  fi
  # 流量统计守护进程；从安装时刻起记录。
  run systemctl enable --now vnstat

  run systemctl enable fail2ban
  # 包安装时服务已启动，必须 restart 才会读到新 jail 配置。
  run systemctl restart fail2ban

  # 必须先放行当前 SSH 的全部监听端口，再设置默认拒绝并启用 UFW。
  local _p
  while IFS= read -r _p; do
    [[ -n "$_p" ]] && fw_allow "$_p/tcp" base-ssh
  done <<<"$(_base_ssh_ports)"
  _base_allow_installed
  run ufw default deny incoming
  run ufw default allow outgoing
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    run ufw --force enable
  else
    local ufw_status
    ufw_status="$(ufw status 2>/dev/null || true)"
    if ! grep -q '^Status: active' <<<"$ufw_status"; then
      confirm_danger "即将启用防火墙 UFW（默认拒绝入站，已先放行 SSH TCP/$ssh_port）" || {
        log_warn "用户取消启用 UFW；SSH 放行规则已保留。"
        return 1
      }
      ufw --force enable
    else log_info "UFW 已启用，保留现有规则。"; fi
  fi
  state_set base installed
  log_info "基础环境完成。运行 okk ports 查看云厂商防火墙需要放行的端口。"
}

mod_uninstall() {
  log_warn "基础环境包含系统包、默认防火墙策略和时区设置；M1 不提供自动卸载，状态保持不变。"
  log_info "请按备份目录逐项人工审查后再恢复，避免卸载依赖或造成远程失联。"
}
