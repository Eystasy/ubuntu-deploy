#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail
# shellcheck disable=SC2034
MOD_ID=backup
MOD_NAME='备份与恢复'
MOD_CATEGORY=tools
MOD_DEPS=()
MOD_MEM_MB=0
MOD_PORTS=''
MOD_MULTI=0
BACKUP_ROOT="${BACKUP_ROOT:-/var/lib/okkk-deploy/backups}"
BACKUP_REMOTE="${BACKUP_REMOTE:-}"
BACKUP_REMOTE_PATH="${BACKUP_REMOTE_PATH:-okkk-backup}"

backup_docker_projects() {
  command -v docker >/dev/null 2>&1 || return 0
  local labels
  labels="$(docker ps -a --format '{{.Label "com.docker.compose.project"}}' 2>/dev/null || true)"
  # 没有 okkk 项目时 grep 无匹配，不能在 pipefail 下报错。
  grep -E '^okkk-' <<<"$labels" | sort -u || true
}
backup_run() {
  local stamp dest tmp project path
  local -a projects=() ids=() paths=() stopped=()
  [[ "$EUID" -eq 0 || "$OKKK_DRY_RUN" == 1 ]] || die '备份需要 root。'
  stamp="$(date +%Y%m%d-%H%M%S)"
  dest="$BACKUP_ROOT/$stamp"
  [[ ! -e "$dest" ]] || dest="$dest-$$"
  [[ "$BACKUP_ROOT" == /* && "$BACKUP_ROOT" != / ]] || die 'BACKUP_ROOT 必须是安全绝对路径。'
  [[ "$BACKUP_ROOT" != *'/../'* && "$BACKUP_ROOT" != */.. && "$BACKUP_ROOT" != *'/./'* ]] || die 'BACKUP_ROOT 不允许包含 . 或 .. 路径段。'
  [[ ! -L "$BACKUP_ROOT" ]] || die 'BACKUP_ROOT 不能是符号链接。'
  [[ -z "$BACKUP_REMOTE" || "$BACKUP_REMOTE" =~ ^[A-Za-z0-9_-]+$ ]] || die 'BACKUP_REMOTE 只能是 rclone remote 名称。'
  [[ "$BACKUP_REMOTE_PATH" =~ ^[A-Za-z0-9_./-]+$ && "$BACKUP_REMOTE_PATH" != *'..'* ]] || die 'BACKUP_REMOTE_PATH 格式不安全。'
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] create %s; mariadb-dump --all-databases; archive installed site/app/config data; pause only okkk Docker projects; retain local 7 days; rclone remote 30 days; cron 03:30\n' "$dest"
    return 0
  fi
  install -d -m 0700 "$dest"
  tmp="$(mktemp -d)"
  local notes_stopped=0
  # shellcheck disable=SC2317,SC2329
  backup_cleanup() {
    local rc=$? p
    trap - EXIT
    for p in "${stopped[@]}"; do docker start "$p" >/dev/null 2>&1 || true; done
    ((!notes_stopped)) || systemctl start notes || true
    rm -rf "$tmp"
    if ((rc != 0)) && [[ -n "${BARK_KEY:-}" ]]; then
      # shellcheck disable=SC1090
      source "$ROOT_DIR/modules/tools/bark.sh"
      bark_send "okkk 备份失败，退出码 $rc" || true
    fi
    exit "$rc"
  }
  trap backup_cleanup EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  if command -v mariadb-dump >/dev/null 2>&1; then
    mariadb-dump --protocol=socket --all-databases --single-transaction --routines --events --triggers | gzip -1 >"$dest/mariadb-all.sql.gz"
  fi
  mapfile -t projects < <(backup_docker_projects || true)
  for project in "${projects[@]}"; do
    mapfile -t ids < <(docker ps -q --filter "label=com.docker.compose.project=$project")
    for id in "${ids[@]}"; do
      docker stop "$id" >/dev/null
      stopped+=("$id")
    done
  done
  # SQLite 需停服务后再打包，避免拿到写到一半的库。
  if systemctl is-active --quiet notes 2>/dev/null; then
    systemctl stop notes
    notes_stopped=1
  fi
  for path in etc/okkk-deploy etc/caddy etc/php etc/mysql etc/docker etc/fail2ban etc/x-ui etc/hysteria etc/ssh/sshd_config etc/ssh/sshd_config.d etc/ufw etc/cron.d usr/local/bin/okk usr/local/x-ui opt/okkk-deploy opt/okkk/apps opt/notes var/lib/notes etc/systemd/system/notes.service etc/systemd/system/okkk-check.service var/www var/lib/caddy var/lib/okkk-deploy/state var/lib/okkk-deploy/trash var/lib/okkk-deploy/backup/ssh-hardening; do
    [[ -e "/$path" ]] && paths+=("$path")
  done
  if ((${#paths[@]})); then tar --numeric-owner -czpf "$dest/filesystem.tar.gz" -C / "${paths[@]}"; fi
  crontab -l >"$dest/root.crontab" 2>/dev/null || true
  printf 'created_at=%s\n' "$(date -Is)" >"$dest/manifest.txt"
  printf 'projects=%s\n' "${projects[*]:-none}" >>"$dest/manifest.txt"
  chmod 0600 "$dest"/*
  for project in "${stopped[@]}"; do docker start "$project" >/dev/null; done
  stopped=()
  ((!notes_stopped)) || systemctl start notes
  notes_stopped=0
  rm -rf "$tmp"
  trap - EXIT
  # 只清理形如时间戳的备份目录，不碰 BACKUP_ROOT 里的其他目录。
  find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -regextype posix-extended -regex '.*/[0-9]{8}-[0-9]{6}(-[0-9]+)?' -mtime +7 -exec rm -rf -- {} +
  if [[ -n "$BACKUP_REMOTE" ]]; then
    command -v rclone >/dev/null 2>&1 || die '配置了 BACKUP_REMOTE 但未安装 rclone。'
    rclone copy "$dest" "$BACKUP_REMOTE:$BACKUP_REMOTE_PATH/$stamp" --create-empty-src-dirs
    rclone delete "$BACKUP_REMOTE:$BACKUP_REMOTE_PATH" --min-age 30d --rmdirs
  fi
  log_info "备份完成：$dest"
}
backup_restore() {
  local backup_dir="$1" answer path project safety
  safety="$BACKUP_ROOT/pre-restore-$(date +%Y%m%d-%H%M%S)"
  local -a restore_ids=() restore_paths=() restore_projects=() ids=()
  [[ "$EUID" -eq 0 || "$OKKK_DRY_RUN" == 1 ]] || die '备份恢复需要 root。'
  [[ "$BACKUP_ROOT" == /* && "$BACKUP_ROOT" != / && "$BACKUP_ROOT" != *'/../'* && "$BACKUP_ROOT" != *'/./'* && ! -L "$BACKUP_ROOT" ]] || die 'BACKUP_ROOT 路径不安全。'
  [[ -d "$backup_dir" && -f "$backup_dir/manifest.txt" ]] || die '备份目录无效（需包含 manifest.txt）。'
  [[ -f "$backup_dir/mariadb-all.sql.gz" || -f "$backup_dir/filesystem.tar.gz" ]] || die '备份目录中没有可恢复的数据。'
  if [[ "$OKKK_DRY_RUN" != 1 ]]; then
    if [[ -f "$backup_dir/mariadb-all.sql.gz" ]]; then gzip -t "$backup_dir/mariadb-all.sql.gz" || die '数据库备份压缩文件校验失败。'; fi
    if [[ -f "$backup_dir/filesystem.tar.gz" ]]; then
      tar -tzf "$backup_dir/filesystem.tar.gz" >/dev/null || die '文件系统归档校验失败。'
      if tar -tzf "$backup_dir/filesystem.tar.gz" | awk 'BEGIN{bad=0} /^\// || /(^|\/)\.\.(\/|$)/ {bad=1} END{exit bad}'; then :; else die '归档包含不安全路径，拒绝恢复。'; fi
    fi
  fi
  [[ "$OKKK_DRY_RUN" == 1 ]] && {
    printf '[dry-run] validate backup %s; create pre-restore safety snapshot; stop okkk Docker projects; restore database and filesystem; restart services\n' "$backup_dir"
    return 0
  }
  read -r -p '恢复会覆盖当前数据库和备份中包含的系统文件。完整输入 yes 确认（回车=取消）：' answer
  [[ "$answer" == yes ]] || die '确认词不匹配，取消恢复。'
  log_warn "先创建当前状态保护快照：$safety"
  install -d -m 0700 "$safety"
  # shellcheck disable=SC2317
  restore_resume() {
    ((!notes_stopped)) || systemctl start notes || true
    if ((${#restore_ids[@]})) && command -v docker >/dev/null 2>&1; then docker start "${restore_ids[@]}" >/dev/null 2>&1 || true; fi
  }
  local notes_stopped=0
  trap restore_resume EXIT
  if command -v mariadb-dump >/dev/null 2>&1; then mariadb-dump --protocol=socket --all-databases --single-transaction | gzip -1 >"$safety/mariadb-all.sql.gz"; fi
  for path in etc/okkk-deploy etc/caddy etc/php etc/mysql etc/docker etc/fail2ban etc/x-ui etc/hysteria etc/ssh/sshd_config etc/ssh/sshd_config.d etc/ufw etc/cron.d usr/local/bin/okk usr/local/x-ui opt/okkk-deploy opt/okkk/apps opt/notes var/lib/notes etc/systemd/system/notes.service etc/systemd/system/okkk-check.service var/www var/lib/caddy var/lib/okkk-deploy/state var/lib/okkk-deploy/trash var/lib/okkk-deploy/backup/ssh-hardening; do [[ -e "/$path" ]] && restore_paths+=("$path"); done
  ((${#restore_paths[@]})) && tar --numeric-owner -czpf "$safety/filesystem.tar.gz" -C / "${restore_paths[@]}"
  crontab -l >"$safety/root.crontab" 2>/dev/null || true
  if command -v docker >/dev/null 2>&1; then
    mapfile -t restore_projects < <(backup_docker_projects || true)
    for project in "${restore_projects[@]}"; do
      mapfile -t ids < <(docker ps -q --filter "label=com.docker.compose.project=$project")
      restore_ids+=("${ids[@]}")
    done
    ((${#restore_ids[@]})) && docker stop "${restore_ids[@]}" >/dev/null
  fi
  [[ ! -f "$backup_dir/mariadb-all.sql.gz" ]] || { gzip -dc "$backup_dir/mariadb-all.sql.gz" | mariadb --protocol=socket; }
  if [[ -f "$backup_dir/filesystem.tar.gz" ]] && tar -tzf "$backup_dir/filesystem.tar.gz" | grep -x 'var/lib/notes/db.sqlite' >/dev/null; then
    if systemctl is-active --quiet notes 2>/dev/null; then
      systemctl stop notes
      notes_stopped=1
    fi
    rm -f /var/lib/notes/db.sqlite-wal /var/lib/notes/db.sqlite-shm
  fi
  [[ ! -f "$backup_dir/filesystem.tar.gz" ]] || tar --numeric-owner -xzpf "$backup_dir/filesystem.tar.gz" -C /
  [[ ! -f "$backup_dir/root.crontab" ]] || crontab "$backup_dir/root.crontab"
  restore_resume
  restore_ids=()
  notes_stopped=0
  trap - EXIT
  systemctl restart mariadb 2>/dev/null || true
  if command -v php >/dev/null 2>&1; then
    local php_version
    php_version="$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')"
    systemctl restart "php${php_version}-fpm" 2>/dev/null || true
  fi
  systemctl restart caddy 2>/dev/null || true
  log_info '恢复命令执行完毕；请按应用实际情况检查服务和站点。'
}
mod_install() {
  [[ "$EUID" -eq 0 || "$OKKK_DRY_RUN" == 1 ]] || die '备份模块需 root。'
  [[ "$BACKUP_ROOT" == /* && "$BACKUP_ROOT" != / && "$BACKUP_ROOT" != *'/../'* && "$BACKUP_ROOT" != *'/./'* && ! -L "$BACKUP_ROOT" ]] || die 'BACKUP_ROOT 路径不安全。'
  [[ -z "$BACKUP_REMOTE" || "$BACKUP_REMOTE" =~ ^[A-Za-z0-9_-]+$ ]] || die 'BACKUP_REMOTE 只能是 rclone remote 名称。'
  [[ "$BACKUP_REMOTE_PATH" =~ ^[A-Za-z0-9_./-]+$ && "$BACKUP_REMOTE_PATH" != *'..'* ]] || die 'BACKUP_REMOTE_PATH 格式不安全。'
  if [[ -n "$BACKUP_REMOTE" ]] && [[ "$OKKK_DRY_RUN" != 1 ]]; then command -v rclone >/dev/null 2>&1 || die '请先安装并配置 rclone（rclone config），再设置 BACKUP_REMOTE。'; fi
  if [[ "$OKKK_DRY_RUN" != 1 ]]; then
    install -d -m 0700 "$BACKUP_ROOT"
    local cron='30 3 * * * /usr/local/bin/okk backup run >> /var/log/okkk-deploy/backup-cron.log 2>&1'
    (
      crontab -l 2>/dev/null | grep -vF '/usr/local/bin/okk backup run' || true
      printf '%s\n' "$cron"
    ) | crontab -
    state_set backup installed
    log_info "每日 03:30 备份任务已安装；本地保留 7 天，远端（配置后）保留 30 天。"
  else
    printf '[dry-run] install cron 30 3 * * *; local retention 7 days; optional rclone remote retention 30 days\n'
  fi
}
mod_status() {
  printf 'Backup root: %s\nRemote: %s\n' "$BACKUP_ROOT" "${BACKUP_REMOTE:-not-configured}"
  [[ ! -d "$BACKUP_ROOT" ]] || find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort | tail -10
  crontab -l 2>/dev/null | grep -F '/usr/local/bin/okk backup run' || true
}
mod_uninstall() {
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] remove backup cron; preserve backup archives and rclone configuration\n'
    return
  fi
  (crontab -l 2>/dev/null | grep -vF '/usr/local/bin/okk backup run' || true) | crontab -
  state_set backup removed
  log_info '备份定时任务已移除；已有备份文件保留。'
}
