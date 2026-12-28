#!/usr/bin/env bash
# shellcheck disable=SC2034,SC1091
# 环境检测页：Caddy 提供静态页面，本机小服务提供 /api/info。
set -Eeuo pipefail
MOD_ID=checkpage
MOD_NAME='环境检测页'
MOD_CATEGORY=apps
MOD_DEPS=(caddy)
MOD_MEM_MB=25
MOD_PORTS='none'
MOD_MULTI=0
APP_ID=checkpage
APP_NAME='环境检测页'
APP_DOMAIN_VAR=CHECKPAGE_DOMAIN
APP_PORT=8790
source "${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}/lib/local-app.sh"

CHECK_APP_DIR="${CHECK_APP_DIR:-/opt/okkk/check}"
CHECK_WEB_DIR="${CHECK_WEB_DIR:-/var/www/check}"
CHECK_UNIT="${CHECK_UNIT:-/etc/systemd/system/okkk-check.service}"

app_dir() { printf '%s' "$CHECK_APP_DIR"; }

_check_healthy() {
  local i
  for ((i = 0; i < 15; i++)); do
    curl -fs -o /dev/null --max-time 8 "http://127.0.0.1:$APP_PORT/api/info" && return 0
    sleep 1
  done
  return 1
}

# 同一域名的旧片段（手动部署的检测页）改名让路，写入失败则还原。
_check_publish() {
  local domain="$1" file moved=() content
  content="$domain {
    encode zstd gzip
    header {
        X-Content-Type-Options nosniff
        Referrer-Policy no-referrer
    }
    handle /api/info {
        reverse_proxy 127.0.0.1:$APP_PORT
    }
    handle {
        root * $CHECK_WEB_DIR
        header Cache-Control no-cache
        file_server
    }
}"
  if [[ "$OKKK_DRY_RUN" != 1 ]]; then
    for file in "$CADDY_CONF_DIR"/*.caddy; do
      [[ -f "$file" && "$file" != "$CADDY_CONF_DIR/app-$APP_ID.caddy" ]] || continue
      grep -Eq "^[[:space:]]*(https?://)?${domain//./\\.}[[:space:]]*\{" "$file" || continue
      mv -f "$file" "$file.pre-okkk"
      moved+=("$file")
      log_warn "原有的 $domain 配置已改名为 $file.pre-okkk"
    done
  fi
  if ! caddy_add "app-$APP_ID" "$content"; then
    for file in "${moved[@]}"; do mv -f "$file.pre-okkk" "$file"; done
    die "检测页的 Caddy 配置写入失败。"
  fi
}

mod_install() {
  local domain
  # 单独安装时让用户确认或改写域名；一键部署（--yes）直接用默认值。
  if [[ "$OKKK_DRY_RUN" != 1 && "$OKKK_YES" != 1 && -t 0 ]]; then
    CHECKPAGE_DOMAIN="$(ask "检测页域名（回车确认，或输入其他域名）" "${CHECKPAGE_DOMAIN:-check.${BASE_DOMAIN:-okkk.top}}")"
    CHECKPAGE_DOMAIN="${CHECKPAGE_DOMAIN,,}"
  fi
  local_app_ask CHECKPAGE_DOMAIN check
  domain="$APP_DOMAIN"
  log_info "安装计划：环境检测页；域名 ${domain}；接口端口 ${APP_PORT}。"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] copy page to %s; systemd okkk-check on 127.0.0.1:%s\n' "$CHECK_WEB_DIR" "$APP_PORT"
    printf '[dry-run] Caddy reverse_proxy %s -> 127.0.0.1:%s; validate; reload\n' "$domain" "$APP_PORT"
    app_write_registry "$domain"
    state_set checkpage installed
    return 0
  fi
  local_app_dns "$domain"
  local_app_caddy_ready
  if ! command -v python3 >/dev/null 2>&1; then
    apt_update
    DEBIAN_FRONTEND=noninteractive apt-get install -y python3
  fi
  if ! systemctl is-active --quiet okkk-check && [[ -n "$(ss -ltnH "sport = :$APP_PORT")" ]]; then
    die "端口 $APP_PORT 已被其他程序占用。"
  fi
  install -d -m 0755 "$CHECK_APP_DIR" "$CHECK_WEB_DIR"
  install -m 0644 "$ROOT_DIR/templates/check/server.py" "$CHECK_APP_DIR/server.py"
  install -m 0644 "$ROOT_DIR/web/check/index.html" "$CHECK_WEB_DIR/index.html"
  install -m 0644 "$ROOT_DIR/templates/check/okkk-check.service" "$CHECK_UNIT"
  systemctl daemon-reload
  systemctl enable okkk-check
  systemctl restart okkk-check
  _check_healthy || die "检测接口启动失败：journalctl -u okkk-check -n 50"
  _check_publish "$domain"
  app_write_registry "$domain"
  state_set checkpage installed
  log_info "检测页已上线：https://${domain}"
}

mod_update() {
  [[ "$OKKK_DRY_RUN" == 1 || -f "$CHECK_APP_DIR/server.py" ]] || die "检测页尚未安装。"
  local OKKK_YES=1
  mod_install
}

mod_status() {
  if [[ ! -f "$CHECK_APP_DIR/server.py" ]]; then
    printf 'checkpage: not installed\n'
    return 1
  fi
  systemctl is-active --quiet okkk-check || {
    log_warn "检测接口未运行。"
    return 1
  }
  log_info "检测页服务运行中。"
}

mod_uninstall() {
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] disable okkk-check; remove Caddy fragment app-checkpage and page files\n'
    state_set checkpage removed
    return 0
  fi
  systemctl disable --now okkk-check 2>/dev/null || true
  caddy_remove app-checkpage || log_warn "Caddy 片段移除失败，请人工检查。"
  rm -f -- "$CHECK_UNIT" "$APP_REGISTRY_DIR/checkpage.env"
  rm -rf -- "$CHECK_APP_DIR" "$CHECK_WEB_DIR"
  systemctl daemon-reload
  state_set checkpage removed
}
