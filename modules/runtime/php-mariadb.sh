#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail

# shellcheck disable=SC2034
MOD_ID="php-mariadb"
MOD_NAME="PHP-FPM + MariaDB"
MOD_CATEGORY="runtime"
MOD_DEPS=()
MOD_MEM_MB=180
MOD_PORTS=""
MOD_MULTI=0

RUNTIME_STATE_DIR="${STATE_DIR:-/var/lib/okkk-deploy/state}"
RUNTIME_MARIADB_CONF="/etc/mysql/mariadb.conf.d/99-okkk-low-mem.cnf"
RUNTIME_PHP_POOL_DIR=""
RUNTIME_PHP_INI_DIR=""
RUNTIME_PHP_VERSION=""

runtime_detect_php() {
  local detected="" dir
  if command -v php >/dev/null 2>&1; then
    detected="$(php -r 'echo PHP_MAJOR_VERSION,".",PHP_MINOR_VERSION;' 2>/dev/null || true)"
  fi
  # PHP CLI 与 FPM 版本可能不一致时，以实际存在的 FPM 池目录为准。
  if [[ ! -d "/etc/php/$detected/fpm/pool.d" ]]; then
    for dir in /etc/php/*/fpm/pool.d; do
      [[ -d "$dir" ]] || continue
      detected="$(basename "$(dirname "$(dirname "$dir")")")"
    done
  fi
  printf '%s' "${detected:-8.3}"
}

runtime_paths() {
  RUNTIME_PHP_VERSION="$(runtime_detect_php)"
  [[ "$RUNTIME_PHP_VERSION" =~ ^[0-9]+\.[0-9]+$ ]] || die "无法识别 PHP 版本：$RUNTIME_PHP_VERSION"
  RUNTIME_PHP_POOL_DIR="/etc/php/$RUNTIME_PHP_VERSION/fpm/pool.d"
  RUNTIME_PHP_INI_DIR="/etc/php/$RUNTIME_PHP_VERSION/fpm/conf.d"
}

runtime_install_packages() {
  local packages=(mariadb-server mariadb-client php-cli php-fpm php-mysql php-curl php-gd php-mbstring php-xml php-zip php-intl php-imagick php-bcmath php-opcache)
  apt_update
  run env DEBIAN_FRONTEND=noninteractive apt-get install -y "${packages[@]}"
  runtime_paths
}

runtime_secure_mariadb() {
  local anonymous_accounts remote_root_accounts account
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] remove anonymous MariaDB accounts and remote root accounts via DROP USER\n'
    printf '[dry-run] enforce root@localhost IDENTIFIED VIA unix_socket; drop test database; remove test grants\n'
    return 0
  fi
  anonymous_accounts="$("$DB_CLI" --protocol=socket -Nse "SELECT CONCAT(QUOTE(User),'@',QUOTE(Host)) FROM mysql.user WHERE User='';")"
  while IFS= read -r account; do
    [[ -n "$account" ]] || continue
    "$DB_CLI" --protocol=socket -e "DROP USER IF EXISTS $account;"
  done <<<"$anonymous_accounts"
  remote_root_accounts="$("$DB_CLI" --protocol=socket -Nse "SELECT CONCAT(QUOTE(User),'@',QUOTE(Host)) FROM mysql.user WHERE User='root' AND Host NOT IN ('localhost','127.0.0.1','::1');")"
  while IFS= read -r account; do
    [[ -n "$account" ]] || continue
    "$DB_CLI" --protocol=socket -e "DROP USER IF EXISTS $account;"
  done <<<"$remote_root_accounts"
  "$DB_CLI" --protocol=socket -e "ALTER USER 'root'@'localhost' IDENTIFIED VIA unix_socket; DROP DATABASE IF EXISTS test; DELETE FROM mysql.db WHERE Db='test' OR Db LIKE 'test\\_%'; FLUSH PRIVILEGES;"
}

runtime_write_mariadb_config() {
  local content
  content=$'# Managed by okkk-deploy\n[mysqld]\nbind-address=127.0.0.1\nskip-name-resolve\nperformance_schema=OFF\ninnodb_buffer_pool_size=64M\ninnodb_log_buffer_size=8M\ninnodb_flush_log_at_trx_commit=2\nkey_buffer_size=8M\nmax_connections=30\ntable_open_cache=200\nthread_cache_size=4\ntmp_table_size=16M\nmax_heap_table_size=16M\n'
  if [[ -e "$RUNTIME_MARIADB_CONF" ]] && ! grep -q '^# Managed by okkk-deploy$' "$RUNTIME_MARIADB_CONF"; then die "拒绝覆盖非 okkk 管理的配置：$RUNTIME_MARIADB_CONF"; fi
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] write %s (innodb_buffer_pool_size=64M, max_connections=30, performance_schema=OFF)\n' "$RUNTIME_MARIADB_CONF"
  else
    install -d -m 0755 "$(dirname "$RUNTIME_MARIADB_CONF")"
    backup_file "$RUNTIME_MARIADB_CONF"
    printf '%s' "$content" >"$RUNTIME_MARIADB_CONF"
    chmod 0644 "$RUNTIME_MARIADB_CONF"
  fi
}

runtime_write_php_config() {
  local pool ini default_pool disabled_pool max_children
  max_children="${PHP_MAX_CHILDREN:-6}"
  valid_int_range "$max_children" 1 32 || die "PHP_MAX_CHILDREN 必须为 1–32 的整数。"
  max_children=$((10#$max_children))
  pool=$'[okkk]\n; Managed by okkk-deploy\nuser = www-data\ngroup = www-data\nlisten = /run/php/okkk-fpm.sock\nlisten.owner = www-data\nlisten.group = www-data\nlisten.mode = 0660\npm = ondemand\npm.max_children = 6\npm.process_idle_timeout = 20s\npm.max_requests = 300\nrequest_terminate_timeout = 120s\n'
  pool="${pool/pm.max_children = 6/pm.max_children = $max_children}"
  ini=$'; okkk managed PHP limits\nmemory_limit=192M\nupload_max_filesize=32M\npost_max_size=40M\nmax_execution_time=120\nmax_input_time=120\nmax_input_vars=3000\n; OPcache\nopcache.enable=1\nopcache.memory_consumption=64\nopcache.interned_strings_buffer=8\nopcache.max_accelerated_files=10000\nopcache.validate_timestamps=1\nopcache.revalidate_freq=2\n'
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] write dedicated PHP-FPM pool for PHP %s: pm=ondemand, pm.max_children=%s, idle_timeout=20s, max_requests=300, socket=/run/php/okkk-fpm.sock\n' "$RUNTIME_PHP_VERSION" "$max_children"
    printf '[dry-run] write 99-okkk.ini: memory_limit=192M, upload_max_filesize=32M, OPcache enabled\n'
    printf '[dry-run] disable default www pool without editing its contents\n'
    return 0
  fi
  install -d -m 0755 "$RUNTIME_PHP_POOL_DIR" "$RUNTIME_PHP_INI_DIR"
  if [[ -e "$RUNTIME_PHP_POOL_DIR/okkk.conf" ]] && ! grep -q '^; Managed by okkk-deploy$' "$RUNTIME_PHP_POOL_DIR/okkk.conf"; then die "拒绝覆盖非 okkk 管理的 PHP-FPM 池。"; fi
  if [[ -e "$RUNTIME_PHP_INI_DIR/99-okkk.ini" ]] && ! grep -q '^; okkk managed PHP limits$' "$RUNTIME_PHP_INI_DIR/99-okkk.ini"; then die "拒绝覆盖非 okkk 管理的 PHP ini。"; fi
  default_pool="$RUNTIME_PHP_POOL_DIR/www.conf"
  disabled_pool=""
  if [[ -f "$default_pool" ]]; then
    backup_file "$default_pool"
    disabled_pool="$default_pool.okkk-disabled"
    if [[ -e "$disabled_pool" ]]; then disabled_pool="$default_pool.okkk-disabled.$(date +%Y%m%d-%H%M%S)"; fi
    mv "$default_pool" "$disabled_pool"
  fi
  backup_file "$RUNTIME_PHP_POOL_DIR/okkk.conf"
  printf '%b' "$pool" >"$RUNTIME_PHP_POOL_DIR/okkk.conf"
  chmod 0644 "$RUNTIME_PHP_POOL_DIR/okkk.conf"
  backup_file "$RUNTIME_PHP_INI_DIR/99-okkk.ini"
  printf '%s' "$ini" >"$RUNTIME_PHP_INI_DIR/99-okkk.ini"
  chmod 0644 "$RUNTIME_PHP_INI_DIR/99-okkk.ini"
  # 重启前先校验 FPM 配置；失败则恢复默认池，避免留下无池可用的 FPM。
  local fpm_bin=""
  if command -v "php-fpm$RUNTIME_PHP_VERSION" >/dev/null 2>&1; then
    fpm_bin="php-fpm$RUNTIME_PHP_VERSION"
  elif [[ -x "/usr/sbin/php-fpm$RUNTIME_PHP_VERSION" ]]; then
    fpm_bin="/usr/sbin/php-fpm$RUNTIME_PHP_VERSION"
  fi
  if [[ -n "$fpm_bin" ]] && ! "$fpm_bin" -t; then
    rm -f "$RUNTIME_PHP_POOL_DIR/okkk.conf"
    if [[ -n "$disabled_pool" && -f "$disabled_pool" ]]; then mv "$disabled_pool" "$default_pool"; fi
    die "PHP-FPM 配置校验失败，已恢复默认 www 池。"
  fi
}

mod_install() {
  if [[ "${EUID}" -ne 0 && "${OKKK_DRY_RUN:-0}" != 1 ]]; then die "PHP-FPM + MariaDB 安装必须以 root 执行。"; fi
  runtime_paths
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    log_info "计划安装 PHP $RUNTIME_PHP_VERSION、MariaDB、PHP 扩展及低内存配置。"
  fi
  runtime_install_packages
  runtime_paths
  run systemctl enable --now mariadb
  runtime_secure_mariadb
  runtime_write_mariadb_config
  runtime_write_php_config
  run systemctl enable --now mariadb
  run systemctl enable --now "php${RUNTIME_PHP_VERSION}-fpm"
  run systemctl restart mariadb
  run systemctl restart "php${RUNTIME_PHP_VERSION}-fpm"
  local caddy_units
  caddy_units="$(systemctl list-unit-files caddy.service --no-legend 2>/dev/null || true)"
  if grep -q caddy <<<"$caddy_units"; then
    run usermod -aG www-data caddy
    run systemctl restart caddy
  fi
  if [[ "$OKKK_DRY_RUN" != 1 ]]; then
    install -d -m 0700 "$RUNTIME_STATE_DIR"
    printf '%s\n' "$RUNTIME_PHP_VERSION" >"$RUNTIME_STATE_DIR/php-version"
    chmod 0600 "$RUNTIME_STATE_DIR/php-version"
  fi
  state_set "$MOD_ID" installed
  log_info "PHP-FPM + MariaDB 安装完成；PHP $RUNTIME_PHP_VERSION，socket=/run/php/okkk-fpm.sock。"
}

mod_status() {
  runtime_paths
  printf 'PHP: '
  if command -v php >/dev/null 2>&1; then php -v 2>/dev/null | head -n1 || true; else echo "not installed"; fi
  printf 'MariaDB: '
  systemctl is-active mariadb 2>/dev/null || true
  printf 'PHP-FPM: '
  systemctl is-active "php${RUNTIME_PHP_VERSION}-fpm" 2>/dev/null || true
  printf 'Socket: '
  [[ -S /run/php/okkk-fpm.sock ]] && echo present || echo missing
}

mod_uninstall() {
  die "为保护现有数据库和站点，M2 不提供运行环境自动卸载；请先备份并人工确认依赖。"
}
