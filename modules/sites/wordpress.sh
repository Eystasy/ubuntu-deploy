#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail

# shellcheck disable=SC2034
MOD_ID="wordpress"
MOD_NAME="WordPress 站点实例"
MOD_CATEGORY="sites"
MOD_DEPS=("php-mariadb" "caddy")
MOD_MEM_MB=0
MOD_PORTS=""
MOD_MULTI=1

SITE_WWW_ROOT="${SITE_WWW_ROOT:-/var/www}"
SITE_TRASH_DIR="${TRASH_DIR:-/var/lib/okkk-deploy/trash}"
SITE_WP_CLI="${WP_CLI_BIN:-/usr/local/bin/wp}"
SITE_WP_CACHE_DIR="${WP_CACHE_DIR:-/var/cache/okkk-deploy/wordpress}"

site_domain_valid() { [[ "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]; }
site_email_valid() { [[ "$1" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]]; }
site_random_token() { openssl rand -hex 4; }
site_is_root() { [[ "${EUID}" -eq 0 ]]; }

site_dns_preflight() {
  local domain="$1" skip="$2" resolved public_ip
  if [[ "${OKKK_DRY_RUN:-0}" == 1 ]]; then
    log_info "dry-run：跳过实际 DNS 与公网 IP 查询。"
    return 0
  fi
  if [[ "$skip" == 1 ]]; then
    log_warn "已跳过 DNS 检查；证书申请可能失败。"
    return 0
  fi
  if ! command -v dig >/dev/null 2>&1; then
    log_info "缺少 dig，自动安装 dnsutils。"
    if ! { apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y dnsutils; }; then
      log_err "安装 dnsutils 失败；可使用 --skip-dns-check 跳过。"
      return 1
    fi
  fi
  command -v curl >/dev/null 2>&1 || {
    log_err "缺少 curl。"
    return 1
  }
  dns_auto "$domain"
  resolved="$(dig +short A "$domain" | awk '/^[0-9.]+$/ {print}' | sort -u)"
  [[ -n "$resolved" ]] || {
    log_err "$domain 没有可用的 A 记录；请先配置 DNS。"
    return 1
  }
  public_ip="$(curl -4 -fsS --connect-timeout 5 --max-time 10 https://api.ipify.org 2>/dev/null || true)"
  [[ "$public_ip" =~ ^[0-9.]+$ ]] || {
    log_err "无法检测服务器公网 IPv4；请确认网络，或使用 --skip-dns-check。"
    return 1
  }
  if ! grep -qxF "$public_ip" <<<"$resolved"; then
    log_err "$domain 解析到 [$(paste -sd, <<<"$resolved")]，但本机公网 IPv4 为 $public_ip。若使用 Cloudflare 橙云，请改为 DNS only 或明确使用 --skip-dns-check。"
    return 1
  fi
  if [[ "$resolved" != "$public_ip" ]]; then
    log_warn "$domain 有多条 A 记录 [${resolved//$'\n'/ }]；非本机记录可能导致证书申请失败。"
  fi
  log_info "DNS 检查通过：$domain -> $public_ip。"
}

site_ensure_runtime() {
  if [[ "$(state_get php-mariadb)" != installed ]]; then
    log_info "自动补齐依赖：PHP-FPM + MariaDB。"
    run_module php-mariadb install
  fi
  if ! command -v caddy >/dev/null 2>&1 || [[ "$(state_get caddy)" != installed ]]; then
    log_info "自动补齐依赖：Caddy。"
    run_module caddy install
  fi
  [[ "${OKKK_DRY_RUN:-0}" == 1 ]] && return 0
  [[ -S /run/php/okkk-fpm.sock ]] || {
    log_err "PHP-FPM socket 不存在；请检查 php-mariadb 服务。"
    return 1
  }
}

site_install_wp_cli() {
  local tmp
  if [[ -x "$SITE_WP_CLI" ]]; then return 0; fi
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] download WP-CLI over HTTPS to %s\n' "$SITE_WP_CLI"
    return 0
  fi
  tmp="$(mktemp)"
  if ! curl -fL --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 2 https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar -o "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  # 上游提供 SHA512 校验值，必须校验后才安装（开发文档供应链要求）。
  local expected actual
  expected="$(curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 2 https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar.sha512 | awk '{print $1}')"
  actual="$(sha512sum "$tmp" | awk '{print $1}')"
  if [[ -z "$expected" || "$expected" != "$actual" ]]; then
    rm -f "$tmp"
    log_err "WP-CLI PHAR SHA512 校验失败，拒绝安装。"
    return 1
  fi
  php "$tmp" --info >/dev/null || {
    rm -f "$tmp"
    log_err "WP-CLI PHAR 验证/执行失败。"
    return 1
  }
  install -m 0755 "$tmp" "$SITE_WP_CLI"
  rm -f "$tmp"
}

site_wp() {
  local directory="$1"
  shift
  runuser -u www-data -- "$SITE_WP_CLI" --path="$directory" "$@"
}

site_prepare_wordpress_files() {
  local directory="$1" language="$2" cache marker
  [[ "$SITE_WP_CACHE_DIR" =~ ^/[A-Za-z0-9_./-]+$ && "$SITE_WP_CACHE_DIR" != "/" ]] || die "WP_CACHE_DIR 必须是安全的绝对目录路径。"
  case "$SITE_WP_CACHE_DIR" in *"/../"* | *"/.." | *"/./"* | *"/.") die "WP_CACHE_DIR 不允许包含 . 或 .. 路径段。" ;; esac
  cache="$SITE_WP_CACHE_DIR/$language"
  [[ ! -L "$cache" ]] || die "WordPress 缓存目录不能是符号链接：$cache"
  marker="$cache/.okkk-cache-marker"
  if [[ -f "$marker" && -f "$cache/wp-includes/version.php" ]]; then
    log_info "复用本机 WordPress 核心缓存（语言：$language）。"
  else
    if [[ -e "$cache" && ! -f "$marker" ]]; then die "WordPress 缓存目录存在但不属于 okkk，拒绝覆盖：$cache"; fi
    if [[ -e "$cache" ]]; then rm -rf -- "$cache"; fi
    install -d -o root -g root -m 0755 "$cache"
    if ! "$SITE_WP_CLI" --allow-root --path="$cache" core download --locale="$language"; then
      rm -rf -- "$cache"
      return 1
    fi
    : >"$marker"
    chmod 0644 "$marker"
  fi
  cp -a "$cache/." "$directory/"
  rm -f "$directory/.okkk-cache-marker"
}

site_render_caddy() {
  local domain="$1" directory="$2" redirect="$3" root content
  root="${ROOT_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)}"
  content="$(grep -v '^#' "$root/templates/caddy/php-site.caddy.tpl")" || return 1
  content="${content//'{{DOMAIN}}'/$domain}"
  content="${content//'{{DOCUMENT_ROOT}}'/$directory}"
  if [[ "$redirect" == 1 ]]; then
    content+=$'\n'"${domain#www.} {"$'\n'"    redir https://$domain{uri} permanent"$'\n'"}"
  fi
  printf '%s' "$content"
}

site_render_typecho_caddy() {
  local domain="$1" directory="$2" redirect="$3" content
  printf -v content '%s {\n    root * %s\n    encode zstd gzip\n    @blocked path /config.inc.php /.env /.git/*\n    @uploads_php path_regexp uploads_php ^/usr/uploads/.*\\.php$\n    respond @blocked 403\n    respond @uploads_php 404\n    php_fastcgi unix//run/php/okkk-fpm.sock\n    file_server\n}' "$domain" "$directory"
  if [[ "$redirect" == 1 ]]; then
    content+=$'\n'"${domain#www.} {"$'\n'"    redir https://$domain{uri} permanent"$'\n'"}"
  fi
  printf '%s' "$content"
}

# 整个函数运行在子 shell 中：trap、umask、变量都不会泄漏到菜单进程。
site_add() (
  if ! site_is_root && [[ "${OKKK_DRY_RUN:-0}" != 1 ]]; then die "站点管理必须以 root 执行。"; fi
  # 不用 local：EXIT trap 需要读到这些变量，子 shell 已保证隔离。
  name="$1" domain="$2" title="$3" email="$4" language="$5" manual="$6" skip_dns="$7" redirect="${8:-0}"
  pass_script="" fragment_created=0 db_created=0 dir_created=0 registry_created=0
  registry_valid_name "$name" || die "实例名仅允许小写字母、数字和短横线，长度不超过 32。"
  # shellcheck disable=SC2030
  SITE_WWW_ROOT="${SITE_WWW_ROOT%/}"
  [[ "$SITE_WWW_ROOT" =~ ^/[A-Za-z0-9_./-]+$ && "$SITE_WWW_ROOT" != "/" ]] || die "SITE_WWW_ROOT 必须是安全的绝对目录路径。"
  case "$SITE_WWW_ROOT" in *"/../"* | *"/.." | *"/./"* | *"/.") die "SITE_WWW_ROOT 不允许包含 . 或 .. 路径段。" ;; esac
  domain="${domain,,}"
  site_domain_valid "$domain" || die "域名格式不合法：$domain"
  site_email_valid "$email" || die "管理员邮箱格式不合法：$email"
  [[ -n "$title" ]] || die "站点标题不能为空。"
  [[ "$language" =~ ^[A-Za-z0-9_-]{2,20}$ ]] || die "语言代码格式不合法。"
  ! registry_site_exists "$name" || die "站点实例已存在：$name"
  local f existing_domain
  for f in "$REGISTRY_DIR"/*.env; do
    [[ -f "$f" ]] || continue
    SITE_NAME="" SITE_DOMAIN=""
    # shellcheck source=/dev/null
    source "$f"
    existing_domain="${SITE_DOMAIN:-}"
    existing_domain="${existing_domain,,}"
    [[ "$existing_domain" != "$domain" ]] || die "域名 $domain 已被站点 ${SITE_NAME:-unknown} 使用。"
  done
  if [[ "$redirect" == 1 ]]; then
    [[ "$domain" == www.*.* ]] || die "--redirect-root 要求 --domain 形如 www.example.com。"
    for f in "$REGISTRY_DIR"/*.env; do
      [[ -f "$f" ]] || continue
      SITE_NAME="" SITE_DOMAIN=""
      # shellcheck source=/dev/null
      source "$f"
      [[ "${SITE_DOMAIN,,}" != "${domain#www.}" ]] || die "根域名 ${domain#www.} 已被站点 $SITE_NAME 使用。"
    done
  fi
  site_count=0
  for f in "$REGISTRY_DIR"/*.env; do
    [[ ! -f "$f" ]] || site_count=$((site_count + 1))
  done
  if ((site_count >= 3)); then
    log_warn "这将是第 $((site_count + 1)) 个站点：请观察 free -h，必要时调整 PHP_MAX_CHILDREN。"
  fi
  log_info "安装计划：WordPress 实例 $name；域名 $domain；独立数据库 wp_${name//-/_}；需要 PHP-FPM + MariaDB 与 Caddy；对外使用 80/tcp、443/tcp、443/udp。"
  if [[ "${OKKK_DRY_RUN:-0}" != 1 ]]; then confirm "确认继续创建站点并按需安装缺失依赖？" y || die "用户取消站点安装。"; fi
  site_dns_preflight "$domain" "$skip_dns"
  [[ "$redirect" == 0 ]] || site_dns_preflight "${domain#www.}" "$skip_dns"
  site_ensure_runtime
  site_install_wp_cli

  directory="$SITE_WWW_ROOT/$name"
  database="wp_${name//-/_}"
  dbuser="u_${name//-/_}"
  dbpass="$(gen_password 40)"
  admin_user="$(pick_user "${WP_ADMIN_USER:-${ADMIN_USER:-}}" "editor_$(site_random_token)")" || die "WordPress 管理员用户名无效。"
  admin_pass="$(pick_password "${WP_ADMIN_PASSWORD:-${ADMIN_PASSWORD:-}}" 32)" || die "WordPress 管理员密码无效。"
  prefix="wp_$(site_random_token)_"

  if [[ -e "$directory" || -L "$directory" ]]; then die "站点目录已存在，拒绝覆盖：$directory"; fi
  if [[ -e "${CADDY_CONF_DIR:-/etc/caddy/conf.d}/site-$name.caddy" ]]; then die "发现同名 Caddy 片段但站点未登记，拒绝覆盖：site-$name.caddy"; fi
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    log_info "计划创建 $domain -> $directory，数据库 $database，独立用户 $dbuser。"
    db_create "$database" "$dbuser" "$dbpass"
    printf '[dry-run] reuse or download verified WordPress core cache; copy files; create protected wp-config.php; automatic install + private password reset (manual=%s)\n' "$manual"
    printf '[dry-run] caddy fragment site-%s; register site; save credentials (values redacted)\n' "$name"
    return 0
  fi

  # shellcheck disable=SC2317,SC2329
  site_add_rollback() {
    local rc=$?
    trap - EXIT
    set +e
    if ((rc != 0)); then
      log_err "站点创建失败，开始回滚本次创建的资源。"
      ((registry_created == 0)) || registry_site_remove "$name"
      if ((fragment_created == 1)); then
        # 重载失败时 caddy_remove 会还原片段；回滚场景必须删掉，否则重试被拦。
        caddy_remove "site-$name" || rm -f -- "${CADDY_CONF_DIR:-/etc/caddy/conf.d}/site-$name.caddy"
      fi
      ((db_created == 0)) || db_drop "$database" "$dbuser"
      [[ -z "$pass_script" ]] || rm -f -- "$pass_script"
      ((dir_created == 0)) || rm -rf -- "$directory"
    fi
    exit "$rc"
  }
  # die / return / set -e 三种失败路径都会经过 EXIT（ERR trap 覆盖不到前两种）。
  trap site_add_rollback EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  db_create "$database" "$dbuser" "$dbpass"
  db_created=1
  install -d -o www-data -g www-data -m 0755 "$directory"
  dir_created=1
  site_prepare_wordpress_files "$directory" "$language"
  chown -R www-data:www-data "$directory"
  auth_key="$(gen_password 64)"
  secure_auth_key="$(gen_password 64)"
  logged_in_key="$(gen_password 64)"
  nonce_key="$(gen_password 64)"
  auth_salt="$(gen_password 64)"
  secure_auth_salt="$(gen_password 64)"
  logged_in_salt="$(gen_password 64)"
  nonce_salt="$(gen_password 64)"
  umask 077
  cat >"$directory/wp-config.php" <<PHP_CONFIG
<?php
define( 'DB_NAME', '$database' );
define( 'DB_USER', '$dbuser' );
define( 'DB_PASSWORD', '$dbpass' );
define( 'DB_HOST', 'localhost' );
define( 'DB_CHARSET', 'utf8mb4' );
define( 'DB_COLLATE', '' );
\$table_prefix = '$prefix';
define( 'AUTH_KEY', '$auth_key' );
define( 'SECURE_AUTH_KEY', '$secure_auth_key' );
define( 'LOGGED_IN_KEY', '$logged_in_key' );
define( 'NONCE_KEY', '$nonce_key' );
define( 'AUTH_SALT', '$auth_salt' );
define( 'SECURE_AUTH_SALT', '$secure_auth_salt' );
define( 'LOGGED_IN_SALT', '$logged_in_salt' );
define( 'NONCE_SALT', '$nonce_salt' );
define( 'DISALLOW_FILE_EDIT', true );
define( 'WP_POST_REVISIONS', 5 );
if ( ! defined( 'ABSPATH' ) ) { define( 'ABSPATH', __DIR__ . '/' ); }
require_once ABSPATH . 'wp-settings.php';
PHP_CONFIG
  chown www-data:www-data "$directory/wp-config.php"
  chmod 0640 "$directory/wp-config.php"
  if [[ "$manual" == 0 ]]; then
    if ! wp_output="$(site_wp "$directory" core install --url="https://$domain" --title="$title" --admin_user="$admin_user" --admin_email="$email" --skip-email 2>&1)"; then
      printf '%s\n' "$wp_output" | sed -E 's/(Admin password:).*/\1 ********/' >&2
      return 1
    fi
    unset wp_output
    site_wp "$directory" option update permalink_structure '/%postname%/'
    pass_script="$(mktemp /tmp/okkk-wp-password.XXXXXX.php)"
    cat >"$pass_script" <<PHP_PASS
<?php
\$user = get_user_by( 'login', '$admin_user' );
if ( ! \$user ) { WP_CLI::error( 'Cannot find generated WordPress administrator.' ); }
wp_set_password( '$admin_pass', \$user->ID );
PHP_PASS
    chown www-data:www-data "$pass_script"
    chmod 0400 "$pass_script"
    site_wp "$directory" eval-file "$pass_script"
    rm -f -- "$pass_script"
    pass_script=""
    site_wp "$directory" post delete 1 --force >/dev/null 2>&1 || true
    site_wp "$directory" plugin delete hello >/dev/null 2>&1 || true
    site_wp "$directory" plugin delete akismet >/dev/null 2>&1 || true
  fi
  chown -R www-data:www-data "$directory"
  find "$directory" -type d -exec chmod 0755 {} +
  find "$directory" -type f -exec chmod 0644 {} +
  chmod 0640 "$directory/wp-config.php"
  caddy_content="$(site_render_caddy "$domain" "$directory" "$redirect")"
  caddy_add "site-$name" "$caddy_content"
  fragment_created=1
  registry_site_add "$name" wordpress "$domain" "$title" "$email" "$language" "$database" "$dbuser" "$directory" "$redirect"
  registry_created=1
  creds=(DB_NAME "$database" DB_USER "$dbuser" DB_PASSWORD "$dbpass")
  if [[ "$manual" == 0 ]]; then
    creds+=(ADMIN_URL "https://$domain/wp-admin/" ADMIN_USER "$admin_user" ADMIN_PASSWORD "$admin_pass")
  else
    creds+=(MANUAL_INSTALL_URL "https://$domain/")
  fi
  cred_save "site-$name" "${creds[@]}"
  trap - EXIT
  state_set wordpress installed
  log_info "站点创建完成：https://$domain"
  if [[ "$manual" == 0 ]]; then log_info "后台：https://$domain/wp-admin/；管理员：$admin_user（密码已写入 root 凭据文件）。"; else log_warn "请访问 https://$domain 完成浏览器安装向导。"; fi
  # 仅在交互终端显示一次，避免密码进入重定向日志。
  if [[ -t 1 ]]; then
    printf '\n---- 本站凭据（仅显示这一次，之后用 okk creds site-%s）----\n' "$name"
    printf '%s=%s\n' "${creds[@]}"
  fi
)

site_enable() {
  local name="$1" content
  if ! site_is_root && [[ "${OKKK_DRY_RUN:-0}" != 1 ]]; then die "站点管理必须以 root 执行。"; fi
  SITE_TYPE="" SITE_DOMAIN="" SITE_DIRECTORY="" SITE_REDIRECT_ROOT=0
  registry_site_load "$name" || die "找不到站点实例：$name"
  [[ -d "$SITE_DIRECTORY" || "${OKKK_DRY_RUN:-0}" == 1 ]] || die "站点目录不存在：$SITE_DIRECTORY"
  if [[ "${SITE_TYPE:-wordpress}" == typecho ]]; then
    content="$(site_render_typecho_caddy "$SITE_DOMAIN" "$SITE_DIRECTORY" "${SITE_REDIRECT_ROOT:-0}")"
  else
    content="$(site_render_caddy "$SITE_DOMAIN" "$SITE_DIRECTORY" "${SITE_REDIRECT_ROOT:-0}")"
  fi
  caddy_add "site-$name" "$content" || die "站点上线失败。"
  log_info "站点已重新上线：https://$SITE_DOMAIN"
}

site_remove() {
  local name="$1" purge="$2" directory database dbuser archive stamp answer
  if ! site_is_root && [[ "${OKKK_DRY_RUN:-0}" != 1 ]]; then die "站点管理必须以 root 执行。"; fi
  registry_site_load "$name" || die "找不到站点实例：$name"
  directory="${SITE_DIRECTORY:-}"
  database="${SITE_DATABASE:-}"
  dbuser="${SITE_DB_USER:-}"
  # 登记文件损坏/被篡改时绝不能把 rm -rf 指向站点根目录之外。
  # shellcheck disable=SC2031
  local www_root="${SITE_WWW_ROOT:-/var/www}"
  www_root="${www_root%/}"
  [[ "$directory" == "$www_root/$name" ]] || die "站点登记目录异常（$directory），拒绝删除操作。"
  if ! db_ident_valid "$database" || ! db_ident_valid "$dbuser"; then die "站点登记数据库信息异常，拒绝删除操作。"; fi
  if [[ "$purge" == 1 ]]; then
    stamp="$(date +%Y%m%d-%H%M%S)"
    archive="$SITE_TRASH_DIR/${name}-${stamp}-$$"
    if [[ "${OKKK_DRY_RUN:-0}" != 1 ]]; then
      answer=""
      read -r -p "请输入实例名 $name 确认永久删除：" answer || true
      [[ "$answer" == "$name" ]] || die "确认名称不匹配，取消删除。"
    fi
    if [[ "${OKKK_DRY_RUN:-0}" == 1 ]]; then
      printf '[dry-run] create protected backup dir %s; export DB %s; archive %s; then remove Caddy, drop DB/user, files and registry\n' "$archive" "$database" "$directory"
      db_export "$database" "$archive/database.sql"
      db_drop "$database" "$dbuser"
      registry_site_remove "$name"
      return 0
    fi
    install -d -m 0700 "$archive"
    db_export "$database" "$archive/database.sql"
    if [[ -d "$directory" ]]; then tar -czf "$archive/site-files.tar.gz" -C "$(dirname "$directory")" "$(basename "$directory")"; fi
    cp -a "$(registry_site_file "$name")" "$archive/site.env"
    chmod 0600 "$archive"/* 2>/dev/null || true
    caddy_remove "site-$name" || log_warn "Caddy 片段移除失败，请人工检查；继续删除已备份的站点数据。"
    db_drop "$database" "$dbuser"
    rm -rf -- "$directory"
    registry_site_remove "$name"
    log_info "站点永久删除；数据库与文件备份保留在 $archive。"
    return 0
  fi
  caddy_remove "site-$name" || return 1
  log_info "站点已下线；文件、数据库和登记均保留；重新上线：okk site enable $name"
}

mod_install() { die "WordPress 是多实例模块，请使用：okk site add --type wordpress ..."; }
mod_status() { registry_site_list; }
