#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail

# Typecho is a browser-installed multi-instance PHP site.
# 整个函数运行在子 shell 中：trap、umask、变量都不会泄漏到菜单进程。
site_add_typecho() (
  name="$1" domain="$2" title="$3" email="$4" language="$5" skip_dns="$6" redirect="${7:-0}" manual="${8:-0}"
  tmp="" db_created=0 dir_created=0 fragment_created=0 registry_created=0
  registry_valid_name "$name" || die "实例名仅允许小写字母、数字和短横线，长度不超过 32。"
  domain="${domain,,}"
  site_domain_valid "$domain" || die "域名格式不合法：$domain"
  site_email_valid "$email" || die "管理员邮箱格式不合法：$email"
  if [[ "$redirect" == 1 && "$domain" != www.*.* ]]; then die "--redirect-root 要求 --domain 形如 www.example.com。"; fi
  [[ -n "$title" ]] || die "站点标题不能为空。"
  [[ "$language" =~ ^[A-Za-z0-9_-]{2,20}$ ]] || die "语言代码格式不合法。"
  ! registry_site_exists "$name" || die "站点实例已存在：$name"
  local f
  for f in "$REGISTRY_DIR"/*.env; do
    [[ -f "$f" ]] || continue
    SITE_NAME="" SITE_DOMAIN=""
    # shellcheck source=/dev/null
    source "$f"
    [[ "${SITE_DOMAIN:-}" == "" || "${SITE_DOMAIN,,}" != "$domain" ]] || die "域名 $domain 已被站点 ${SITE_NAME:-unknown} 使用。"
  done
  SITE_WWW_ROOT="${SITE_WWW_ROOT:-/var/www}"
  SITE_WWW_ROOT="${SITE_WWW_ROOT%/}"
  [[ "$SITE_WWW_ROOT" =~ ^/[A-Za-z0-9_./-]+$ && "$SITE_WWW_ROOT" != / ]] || die 'SITE_WWW_ROOT 必须是安全绝对路径。'
  case "$SITE_WWW_ROOT" in *'/../'* | *'/..' | *'/./'* | *'/.') die 'SITE_WWW_ROOT 不允许包含 . 或 .. 路径段。' ;; esac
  [[ ! -L "$SITE_WWW_ROOT" ]] || die 'SITE_WWW_ROOT 不能是符号链接。'
  directory="$SITE_WWW_ROOT/$name"
  database="tp_${name//-/_}"
  dbuser="u_${name//-/_}"
  dbpass="$(gen_password 40)"
  [[ ! -e "$directory" && ! -L "$directory" ]] || die "站点目录已存在，拒绝覆盖：$directory"
  log_info "安装计划：Typecho 实例 $name；域名 $domain；独立数据库 $database。"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    site_ensure_runtime
    site_dns_preflight "$domain" "$skip_dns"
    db_create "$database" "$dbuser" REDACTED
    printf '[dry-run] download Typecho release over HTTPS; prepare %s; Caddy PHP site fragment; register; save database credentials (redacted)\n' "$directory"
    return 0
  fi
  confirm "确认继续创建 Typecho 实例并按需安装缺失依赖？" y || die "用户取消 Typecho 安装。"
  site_dns_preflight "$domain" "$skip_dns"
  site_ensure_runtime
  [[ -S /run/php/okkk-fpm.sock ]] || die "PHP-FPM socket 不存在。"
  [[ ! -e "${CADDY_CONF_DIR:-/etc/caddy/conf.d}/site-$name.caddy" ]] || die "Caddy 片段已存在。"
  local archive top
  tmp="$(mktemp -d)"
  archive="$tmp/typecho.zip"
  if ! curl -fL --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 2 'https://github.com/typecho/typecho/releases/latest/download/typecho.zip' -o "$archive"; then
    rm -rf "$tmp"
    die "Typecho 下载失败。"
  fi
  unzip -tq "$archive" >/dev/null || {
    rm -rf "$tmp"
    die "Typecho ZIP 校验失败。"
  }
  if ! unzip -Z1 "$archive" | awk 'BEGIN{bad=0} /^\// || /(^|\/)\.\.(\/|$)/ {bad=1} END{exit bad}'; then
    rm -rf "$tmp"
    die "Typecho ZIP 含不安全路径，拒绝解压。"
  fi
  mkdir "$tmp/src"
  unzip -q "$archive" -d "$tmp/src"
  top="$tmp/src"
  if [[ ! -f "$top/index.php" ]]; then
    local index
    index="$(find "$tmp/src" -mindepth 2 -maxdepth 3 -type f -name index.php -print -quit)"
    [[ -n "$index" ]] || {
      rm -rf "$tmp"
      die "Typecho 压缩包结构异常，未找到 index.php。"
    }
    top="$(dirname "$index")"
  fi
  if [[ -n "$(find "$tmp/src" -type l -print -quit)" ]]; then
    rm -rf "$tmp"
    die "Typecho 压缩包含符号链接，拒绝部署。"
  fi
  # shellcheck disable=SC2317,SC2329
  typecho_add_rollback() {
    local rc=$?
    trap - EXIT
    set +e
    if ((rc != 0)); then
      log_err 'Typecho 创建失败，回滚本次新建资源。'
      ((registry_created == 0)) || registry_site_remove "$name"
      if ((fragment_created == 1)); then
        caddy_remove "site-$name" || rm -f -- "${CADDY_CONF_DIR:-/etc/caddy/conf.d}/site-$name.caddy"
      fi
      ((db_created == 0)) || db_drop "$database" "$dbuser"
      ((dir_created == 0)) || rm -rf -- "$directory"
      [[ -z "$tmp" ]] || rm -rf -- "$tmp"
    fi
    exit "$rc"
  }
  trap typecho_add_rollback EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  db_create "$database" "$dbuser" "$dbpass"
  db_created=1
  install -d -o www-data -g www-data -m 0755 "$directory"
  dir_created=1
  cp -a "$top/." "$directory/"
  chown -R www-data:www-data "$directory"
  find "$directory" -type d -exec chmod 0755 {} +
  find "$directory" -type f -exec chmod 0644 {} +
  local admin_user="" admin_pass=""
  if [[ "$manual" == 0 ]]; then
    admin_user="$(pick_user "${TYPECHO_ADMIN_USER:-${ADMIN_USER:-}}" admin)" || die "Typecho 管理员用户名无效。"
    admin_pass="$(pick_password "${TYPECHO_ADMIN_PASSWORD:-${ADMIN_PASSWORD:-}}" 32)" || die "Typecho 管理员密码无效。"
    typecho_cli_install "$directory" "$database" "$dbuser" "$dbpass" "$domain" "$admin_user" "$admin_pass" "$email" ||
      die "Typecho 命令行安装失败。"
  fi
  content="$(site_render_typecho_caddy "$domain" "$directory" "$redirect")"
  caddy_add "site-$name" "$content"
  fragment_created=1
  registry_site_add "$name" typecho "$domain" "$title" "$email" "$language" "$database" "$dbuser" "$directory" "$redirect"
  registry_created=1
  local -a creds=(DB_NAME "$database" DB_USER "$dbuser" DB_PASSWORD "$dbpass")
  if [[ "$manual" == 0 ]]; then
    creds+=(ADMIN_URL "https://$domain/admin/" ADMIN_USER "$admin_user" ADMIN_PASSWORD "$admin_pass")
  else
    creds+=(INSTALL_URL "https://$domain/")
  fi
  cred_save "site-$name" "${creds[@]}"
  rm -rf "$tmp"
  tmp=""
  state_set typecho installed
  trap - EXIT
  if [[ "$manual" == 0 ]]; then
    log_info "Typecho 安装完成：https://$domain/admin/（账号见 okk creds site-$name）。"
  else
    log_warn "请访问 https://$domain/ 完成向导，之后删除 $directory/install.php。"
  fi
)

# 用 Typecho 自带的命令行安装模式完成初始化；密码经环境变量传递，不进进程参数。
typecho_cli_install() (
  local directory="$1" output
  export TYPECHO_DB_ADAPTER=Pdo_Mysql TYPECHO_DB_HOST=localhost TYPECHO_DB_PORT=3306 \
    TYPECHO_DB_DATABASE="$2" TYPECHO_DB_USER="$3" TYPECHO_DB_PASSWORD="$4" \
    TYPECHO_DB_CHARSET=utf8mb4 TYPECHO_DB_ENGINE=InnoDB TYPECHO_DB_NEXT=none \
    TYPECHO_SITE_URL="https://$5" TYPECHO_USER_NAME="$6" TYPECHO_USER_PASSWORD="$7" TYPECHO_USER_MAIL="$8"
  cd "$directory" || exit 1
  if ! output="$(runuser -u www-data -- php install.php 2>&1)" || [[ ! -s config.inc.php ]]; then
    printf '%s\n' "${output//"$7"/********}" >&2
    exit 1
  fi
  rm -f install.php
  chmod 0640 config.inc.php
)
