#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail

# shellcheck disable=SC2034
MOD_ID="caddy"
MOD_NAME="Caddy"
MOD_CATEGORY="core"
MOD_DEPS=()
MOD_MEM_MB=25
MOD_PORTS="tcp:80 tcp:443 udp:443"
MOD_MULTI=0

_caddy_is_package_default() {
  local want
  want="$(dpkg-query -W -f='${Conffiles}\n' caddy 2>/dev/null | awk -v f="$1" '$1 == f {print $2}')"
  [[ -n "$want" && -f "$1" && "$(md5sum "$1" | awk '{print $1}')" == "$want" ]]
}

mod_installed() { command -v caddy >/dev/null 2>&1; }
mod_status() { systemctl status caddy --no-pager 2>/dev/null || true; }

mod_install() {
  local key_tmp source_file source_tmp caddyfile_tmp email="${ACME_EMAIL:-}" had_caddyfile=0
  [[ -e /etc/caddy/Caddyfile ]] && had_caddyfile=1
  if [[ -n "$email" ]] && ! [[ "$email" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,63}$ ]]; then
    log_err "ACME_EMAIL 格式无效；请填写有效的邮箱地址。"
    return 2
  fi
  command -v apt-get >/dev/null 2>&1 || {
    log_err "Caddy 模块仅支持 apt 系统。"
    return 1
  }
  # 带 Cloudflare 插件的 Caddy 会被 apt-mark hold；保留它，只补防火墙和状态。
  if [[ "$OKKK_DRY_RUN" != 1 ]] && command -v caddy >/dev/null 2>&1 && apt-mark showhold | grep -qx caddy; then
    log_info "检测到已锁定版本的 Caddy，沿用现有程序和主配置。"
    systemctl enable --now caddy
    fw_allow 80/tcp caddy
    fw_allow 443/tcp caddy
    fw_allow 443/udp caddy
    state_set caddy installed
    return 0
  fi
  apt_update
  run apt-get install -y debian-keyring debian-archive-keyring apt-transport-https curl gnupg
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    log_info "配置 Caddy 官方稳定版 APT 源并安装 caddy。"
    run curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/gpg.key
    apt_update
    run apt-get install -y caddy
    log_info "创建 /etc/caddy/Caddyfile（仅全局邮箱与 conf.d import）。"
  else
    install -d -m 0755 /usr/share/keyrings /etc/apt/sources.list.d /etc/caddy/conf.d
    key_tmp="$(mktemp)"
    if ! curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --batch --yes --dearmor -o "$key_tmp"; then
      rm -f "$key_tmp"
      log_err "获取 Caddy 仓库签名密钥失败。"
      return 1
    fi
    if [[ -e /usr/share/keyrings/caddy-stable-archive-keyring.gpg ]]; then backup_file /usr/share/keyrings/caddy-stable-archive-keyring.gpg; fi
    install -m 0644 "$key_tmp" /usr/share/keyrings/caddy-stable-archive-keyring.gpg
    rm -f "$key_tmp"
    source_file=/etc/apt/sources.list.d/caddy-stable.list
    if [[ -e "$source_file" ]] && ! grep -q 'dl.cloudsmith.io/public/caddy/stable' "$source_file"; then
      log_err "检测到非 Caddy 管理的源文件 $source_file；为避免覆盖，停止。"
      return 1
    fi
    if [[ ! -f "$source_file" ]]; then
      source_tmp="$(mktemp)"
      if ! curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt -o "$source_tmp" || ! grep -q 'dl.cloudsmith.io/public/caddy/stable' "$source_tmp"; then
        rm -f "$source_tmp"
        log_err "获取 Caddy APT 源配置失败。"
        return 1
      fi
      install -m 0644 "$source_tmp" "$source_file"
      rm -f "$source_tmp"
    else
      log_info "Caddy 官方源已存在。"
    fi
    apt_update
    DEBIAN_FRONTEND=noninteractive apt-get install -y -o Dpkg::Options::=--force-confold caddy
    install -d -m 0755 /etc/caddy/conf.d
    if ((had_caddyfile == 0)) || grep -q '^# managed by okkk-deploy$' /etc/caddy/Caddyfile || _caddy_is_package_default /etc/caddy/Caddyfile; then
      # 只替换首次安装生成的、从未改过的包默认文件（覆盖上次中途失败的情况），
      # 或 okkk 自己生成的主文件（例如 ACME 邮箱变更）；手工文件不覆盖。
      backup_file /etc/caddy/Caddyfile
      caddyfile_tmp="$(mktemp)"
      if [[ -n "$email" ]]; then
        printf '# managed by okkk-deploy\n{\n    email %s\n}\nimport /etc/caddy/conf.d/*.caddy\n' "$email" >"$caddyfile_tmp"
      else
        printf '# managed by okkk-deploy\n{\n}\nimport /etc/caddy/conf.d/*.caddy\n' >"$caddyfile_tmp"
      fi
      chmod 0644 "$caddyfile_tmp"
      mv -f "$caddyfile_tmp" /etc/caddy/Caddyfile
    else
      log_warn "检测到安装前已存在 /etc/caddy/Caddyfile；为保护手工配置，不覆盖。请确认其中包含 import /etc/caddy/conf.d/*.caddy。"
    fi
    if id caddy >/dev/null 2>&1 && getent group www-data >/dev/null 2>&1; then
      usermod -aG www-data caddy
    fi
    caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
    systemctl enable --now caddy
    systemctl restart caddy
  fi
  fw_allow 80/tcp caddy
  fw_allow 443/tcp caddy
  fw_allow 443/udp caddy
  state_set caddy installed
  log_info "Caddy 已安装。空 conf.d 不会触发证书申请；DNS 指向本机后，添加站点片段时才申请证书。"
}

mod_uninstall() {
  log_warn "M1 不提供 Caddy 自动卸载，避免影响站点、证书和反向代理应用；状态保持不变。"
  log_info "请先确认没有任何依赖 Caddy 的站点或应用，再人工规划卸载与防火墙回收。"
}
