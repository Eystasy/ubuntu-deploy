#!/usr/bin/env bash
# shellcheck disable=SC2034,SC1091
# Notes（Eystasy/notes-app）：原生 systemd 服务。目录与上游安装脚本一致，可直接接管。
set -Eeuo pipefail
MOD_ID=notes
MOD_NAME='Notes'
MOD_CATEGORY=apps
MOD_DEPS=(caddy)
MOD_MEM_MB=80
MOD_PORTS='none'
MOD_MULTI=0
APP_ID=notes
APP_NAME='Notes'
APP_DOMAIN_VAR=NOTES_DOMAIN
APP_PORT=1234
source "${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}/lib/local-app.sh"

NOTES_REPO="${NOTES_REPO:-https://github.com/Eystasy/notes-app.git}"
NOTES_REF="${NOTES_REF:-main}"
NOTES_APP_DIR="${NOTES_APP_DIR:-/opt/notes}"
NOTES_WEB_DIR="${NOTES_WEB_DIR:-/var/www/notes}"
NOTES_DATA_DIR="${NOTES_DATA_DIR:-/var/lib/notes}"
NOTES_BACKUP_DIR="${NOTES_BACKUP_DIR:-/var/backups/notes}"
NOTES_UNIT="${NOTES_UNIT:-/etc/systemd/system/notes.service}"

app_dir() { printf '%s' "$NOTES_APP_DIR"; }

_notes_healthy() {
  local i
  for ((i = 0; i < 30; i++)); do
    curl -fsS --max-time 2 "http://127.0.0.1:$APP_PORT/api/health" >/dev/null 2>&1 && return 0
    sleep 1
  done
  return 1
}

_notes_dependencies() {
  local major=0 script
  apt_update
  DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl git sqlite3 build-essential python3
  if command -v node >/dev/null 2>&1; then major="$(node -p 'process.versions.node.split(".")[0]')"; fi
  if ((major < 22)); then
    script="$(mktemp)"
    curl -fsSL https://deb.nodesource.com/setup_22.x -o "$script"
    bash "$script"
    rm -f "$script"
    DEBIAN_FRONTEND=noninteractive apt-get install -y nodejs
  fi
}

# 全部构建成功后才替换线上文件。
_notes_deploy_files() (
  tmp="$(mktemp -d /var/tmp/okkk-notes.XXXXXX)"
  trap 'rm -rf "$tmp"' EXIT
  src="$tmp/source"
  git clone --depth 1 --branch "$NOTES_REF" "$NOTES_REPO" "$src"
  (cd "$src/server" && npm ci && npm run build)
  (cd "$src/web" && npm ci && npm run build)

  getent group notes >/dev/null || groupadd --system notes
  id notes >/dev/null 2>&1 || useradd --system --gid notes --home-dir "$NOTES_DATA_DIR" --shell /usr/sbin/nologin notes
  install -d -o notes -g notes -m 0700 "$NOTES_DATA_DIR" "$NOTES_BACKUP_DIR"
  install -d -m 0755 "$NOTES_APP_DIR" "$NOTES_APP_DIR/deploy" "$NOTES_WEB_DIR"

  if [[ -f "$NOTES_DATA_DIR/db.sqlite" ]]; then
    backup="$NOTES_BACKUP_DIR/manual-$(date +%F-%H%M%S).sqlite"
    (umask 077 && sqlite3 "$NOTES_DATA_DIR/db.sqlite" ".backup '$backup'")
    chown notes:notes "$backup"
    [[ "$(sqlite3 "$backup" 'PRAGMA integrity_check;')" == ok ]] || die "数据库备份校验失败，未更新。"
    log_info "更新前备份：$backup"
  fi
  [[ ! -f "$NOTES_APP_DIR/server.mjs" ]] || cp -a "$NOTES_APP_DIR/server.mjs" "$tmp/server.old"
  cp -a "$NOTES_WEB_DIR" "$tmp/web.old"

  install -m 0755 "$src/server/dist/server.mjs" "$NOTES_APP_DIR/server.mjs"
  cp -r "$src/web/dist/." "$NOTES_WEB_DIR/"
  cp -r "$src/deploy/." "$NOTES_APP_DIR/deploy/"
  install -m 0644 "$src/deploy/backup.sh" "$src/deploy/restore.sh" "$NOTES_APP_DIR/"

  # 已有的服务文件只改域名，保留手动加的环境变量。
  [[ -f "$NOTES_UNIT" ]] || install -m 0644 "$src/deploy/notes.service" "$NOTES_UNIT"
  sed -i "s|^Environment=PUBLIC_ORIGIN=.*|Environment=PUBLIC_ORIGIN=https://$NOTES_DOMAIN|; s|^ExecStart=[^ ]*node |ExecStart=$(command -v node) |" "$NOTES_UNIT"
  sed "s/ns\.okkk\.top/$NOTES_DOMAIN/g" "$src/deploy/notes.caddy" >"$NOTES_APP_DIR/site.caddy"

  systemctl daemon-reload
  systemctl enable notes
  if ! { systemctl restart notes && _notes_healthy; }; then
    if [[ -f "$tmp/server.old" ]]; then
      install -m 0755 "$tmp/server.old" "$NOTES_APP_DIR/server.mjs"
      rm -rf "$NOTES_WEB_DIR"
      cp -a "$tmp/web.old" "$NOTES_WEB_DIR"
      systemctl restart notes || true
      die "新版本启动失败，已换回旧版本。日志：journalctl -u notes -n 80"
    fi
    die "Notes 启动失败。日志：journalctl -u notes -n 80"
  fi
)

# 只在全新数据库上创建管理员。
_notes_init_admin() {
  local user output password count
  count="$(sqlite3 "$NOTES_DATA_DIR/db.sqlite" 'SELECT COUNT(*) FROM users;')"
  if ((count > 0)); then
    log_info "Notes 已有账号，保持不变。"
    return 0
  fi
  user="$(pick_user "${ADMIN_USER:-}" admin)" || die "ADMIN_USER 无效。"
  output="$(cd / && runuser -u notes -- env DB_PATH="$NOTES_DATA_DIR/db.sqlite" "$(command -v node)" "$NOTES_APP_DIR/server.mjs" create-admin "$user")" ||
    die "创建 Notes 管理员失败。"
  password="$(sed -n 's/^临时密码：//p' <<<"$output")"
  [[ -n "$password" ]] || die "没有读到临时密码。可执行 server.mjs reset-admin $user 重置。"
  cred_save notes ADMIN_USERNAME "$user" TEMP_PASSWORD "$password"
  log_info "Notes 管理员已创建，首次登录须改密码：okk creds notes"
}

mod_install() {
  local domain available=0
  local_app_ask NOTES_DOMAIN ns
  domain="$APP_DOMAIN"
  log_info "安装计划：Notes；域名 ${domain}；本机端口 ${APP_PORT}；数据目录 ${NOTES_DATA_DIR}。"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] clone %s (%s); build server and web; systemd notes on 127.0.0.1:%s\n' "$NOTES_REPO" "$NOTES_REF" "$APP_PORT"
    printf '[dry-run] Caddy reverse_proxy %s -> 127.0.0.1:%s; validate; reload\n' "$domain" "$APP_PORT"
    app_write_registry "$domain"
    state_set notes installed
    return 0
  fi
  if [[ -r /proc/meminfo ]]; then
    available="$(awk '/^(MemAvailable|SwapFree):/ {kb += $2} END {print int(kb/1024)}' /proc/meminfo)"
    if ((available < 1200)); then
      log_warn "可用内存加 Swap 仅 ${available} MiB，构建网页端可能被系统杀掉。建议先执行 okk 21 配置 Swap。"
      confirm "仍要继续？" || return 1
    fi
  fi
  local_app_dns "$domain"
  local_app_caddy_ready
  _notes_dependencies
  if ! systemctl is-active --quiet notes && [[ -n "$(ss -ltnH "sport = :$APP_PORT")" ]]; then
    die "端口 $APP_PORT 已被其他程序占用。"
  fi
  _notes_deploy_files
  _notes_init_admin
  local_app_publish notes "$(grep -v '^#' "$NOTES_APP_DIR/site.caddy")"
  local_app_retire_command /usr/local/bin/notes 'Eystasy/notes-app'
  app_write_registry "$domain"
  state_set notes installed
  log_info "Notes 已启动：https://${domain}（账号：okk creds notes）"
}

mod_update() {
  [[ "$OKKK_DRY_RUN" == 1 || -f "$NOTES_APP_DIR/server.mjs" ]] || die "Notes 尚未安装。"
  mod_install
}

mod_status() {
  if [[ ! -f "$NOTES_APP_DIR/server.mjs" ]]; then
    printf 'notes: not installed\n'
    return 1
  fi
  systemctl status notes --no-pager 2>/dev/null | head -n 5 || true
  _notes_healthy || {
    log_warn "Notes 健康检查失败。"
    return 1
  }
  log_info "Notes 健康检查通过。"
}

mod_uninstall() {
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] disable notes service; remove Caddy fragment app-notes; preserve %s\n' "$NOTES_DATA_DIR"
    state_set notes removed
    return 0
  fi
  systemctl disable --now notes 2>/dev/null || true
  caddy_remove app-notes || log_warn "Caddy 片段移除失败，请人工检查。"
  rm -f -- "$APP_REGISTRY_DIR/notes.env"
  state_set notes removed
  log_warn "Notes 已下线；数据库 ${NOTES_DATA_DIR}、程序和账号保留。"
}
