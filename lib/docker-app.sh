#!/usr/bin/env bash
set -Eeuo pipefail

APP_ROOT="${APP_ROOT:-/opt/okkk/apps}"
APP_REGISTRY_DIR="${APP_REGISTRY_DIR:-/etc/okkk-deploy/apps.d}"
APP_PORT="${APP_PORT:-}"

app_valid_domain() { [[ "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]; }
app_domain_preflight() {
  local domain="$1" records
  app_valid_domain "$domain" || die "应用域名格式无效：$domain"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    log_info "dry-run：跳过 DNS A 记录检查 $domain"
    return 0
  fi
  dns_auto "$domain"
  command -v dig >/dev/null 2>&1 || die "缺少 dig/dnsutils；请先安装 dnsutils。"
  records="$(dig +short A "$domain" | awk '/^[0-9.]+$/ {print}' | sort -u)"
  [[ -n "$records" ]] || die "$domain 没有 A 记录；请先配置 DNS。"
}

app_get_domain() {
  local var="$1" prefix="$2" domain=""
  # Indirect expansion is limited to constant variable names authored by app modules.
  domain="${!var:-}"
  if [[ -z "$domain" && -n "${BASE_DOMAIN:-}" ]]; then domain="${prefix}.${BASE_DOMAIN}"; fi
  printf '%s' "$domain"
}

app_compose_file() { printf '%s/compose.yaml' "$APP_ROOT/$APP_ID"; }
app_env_file() { printf '%s/.env' "$APP_ROOT/$APP_ID"; }
app_dir() { printf '%s' "$APP_ROOT/$APP_ID"; }

app_write_registry() {
  local domain="$1" dir file
  dir="$APP_REGISTRY_DIR"
  file="$dir/$APP_ID.env"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] write app registry %s domain=%s\n' "$file" "$domain"
    return 0
  fi
  install -d -m 0700 "$dir"
  (
    umask 077
    {
      printf 'APP_ID=%q\n' "$APP_ID"
      printf 'APP_DOMAIN=%q\n' "$domain"
      printf 'APP_DIRECTORY=%q\n' "$(app_dir)"
      printf 'APP_PORT=%q\n' "$APP_PORT"
    } >"$file"
  )
  chmod 0600 "$file"
}

app_write_caddy() {
  local domain="$1" content
  if [[ "$APP_ID" == nezha ]]; then
    content=$(
      cat <<CADDY
${domain} {
    encode zstd gzip
    @grpc header Content-Type application/grpc*
    reverse_proxy @grpc h2c://127.0.0.1:${APP_PORT}
    reverse_proxy 127.0.0.1:${APP_PORT}
}
CADDY
    )
  else
    content=$(
      cat <<CADDY
${domain} {
    encode zstd gzip
    reverse_proxy 127.0.0.1:${APP_PORT}
}
CADDY
    )
  fi
  caddy_add "app-${APP_ID}" "$content"
}

app_compose_up() {
  local dir
  dir="$(app_dir)"
  run docker compose --project-name "okkk-${APP_ID}" --project-directory "$dir" -f "$(app_compose_file)" up -d
}

app_install() {
  local domain="$1" prefix="$2" template="$3" port="$4" memory="$5"
  local dir env_file compose_file tmp
  APP_DOMAIN="$(app_get_domain "$APP_DOMAIN_VAR" "$prefix")"
  domain="$APP_DOMAIN"
  [[ -n "$domain" ]] || domain="$(ask "${APP_NAME} 域名（A 记录指向服务器）" "")"
  app_valid_domain "$domain" || die "请配置有效的 ${APP_DOMAIN_VAR}。"
  app_domain_preflight "$domain"
  if [[ "$APP_ID" == kuma || "$APP_ID" == linkding ]]; then
    local available_mb=0
    if [[ -r /proc/meminfo ]]; then available_mb="$(awk '/MemAvailable:/ {print int($2/1024)}' /proc/meminfo)"; fi
    if [[ "$OKKK_DRY_RUN" != 1 && "$available_mb" -gt 0 && "$available_mb" -lt 500 ]]; then
      log_warn "当前可用内存约 ${available_mb} MiB；${APP_NAME} 属于较高内存应用，开发文档建议最后安装。"
      confirm "仍要继续安装 ${APP_NAME}？" || return 1
    fi
  fi
  [[ "$(state_get docker)" == installed ]] || run_module docker install
  [[ "$(state_get caddy)" == installed ]] || run_module caddy install
  [[ "$APP_ROOT" == /* && "$APP_ROOT" != / && "/$APP_ROOT/" != */../* ]] || die "APP_ROOT 必须是安全的绝对路径，且不能包含 .. 路径段。"
  [[ ! -L "$APP_ROOT" ]] || die "APP_ROOT 不允许是符号链接：$APP_ROOT"
  dir="$(app_dir)"
  env_file="$(app_env_file)"
  compose_file="$(app_compose_file)"
  if [[ -L "$dir" || -L "$dir/data" ]]; then die "应用目录或 data 目录是符号链接，拒绝操作：$dir"; fi
  if [[ -e "$dir" && ! -d "$dir" ]]; then die "应用路径已存在但不是目录：$dir"; fi
  if [[ -d "$dir" && -f "$compose_file" ]] && grep -q '^# managed by okkk-deploy$' "$compose_file"; then
    log_info "检测到已登记的 ${APP_NAME}，将按当前配置幂等更新容器；数据目录保留。"
  elif [[ -e "$compose_file" ]]; then
    die "拒绝覆盖非 okkk-deploy 管理的 Compose 文件：$compose_file"
  fi
  log_info "安装计划：${APP_NAME}；域名 ${domain}；本机端口 ${port}；内存上限 ${memory}；数据目录 ${dir}。"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] create %s and persistent data directory\n' "$dir"
    printf '[dry-run] render %s -> %s; ports 127.0.0.1:%s:%s; mem_limit %s\n' "$template" "$compose_file" "$port" "${APP_CONTAINER_PORT:-$port}" "$memory"
    printf '[dry-run] docker compose --project-name okkk-%s up -d\n' "$APP_ID"
    printf '[dry-run] Caddy reverse_proxy %s -> 127.0.0.1:%s; validate; reload\n' "$domain" "$port"
    app_write_registry "$domain"
    state_set "$APP_ID" installed
    return 0
  fi
  install -d -m 0755 "$dir" "$dir/data"
  # 只在 data 为空时设置顶层属主；已有数据绝不递归 chown（各应用 UID 不同，
  # 入口脚本会在容器内自行修正，递归改属主反而可能弄坏现有数据）。
  if [[ -z "$(ls -A "$dir/data" 2>/dev/null)" ]]; then
    chown 1000:1000 "$dir/data" || true
  fi
  chmod 0750 "$dir/data"
  if [[ -f "$env_file" && ("$APP_ID" == vaultwarden || "$APP_ID" == linkding) ]]; then
    # 域名变更重装时同步 .env 里的域名项，其余内容（含密码）保留。
    APP_ENV_KEY="$([[ "$APP_ID" == vaultwarden ]] && echo VAULT_DOMAIN || echo LD_CSRF_TRUSTED_ORIGINS)" \
    APP_ENV_VALUE="https://${domain}" python3 - "$env_file" <<'PYENV'
import os, sys, tempfile
path, key, value = sys.argv[1], os.environ['APP_ENV_KEY'], os.environ['APP_ENV_VALUE']
with open(path, encoding='utf-8') as f: lines = f.read().splitlines()
lines = [line for line in lines if not line.startswith(key + '=')]
lines.insert(0, key + '=' + value)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix='.env.')
with os.fdopen(fd, 'w', encoding='utf-8') as f: f.write('\n'.join(lines) + '\n')
os.chmod(tmp, 0o600); os.replace(tmp, path)
PYENV
  fi
  if [[ ! -f "$env_file" ]]; then
    local _old_umask
    _old_umask="$(umask)"
    umask 077
    case "$APP_ID" in
      linkding)
        local ld_user ld_password
        ld_user="$(pick_user "${LINKDING_ADMIN_USER:-${ADMIN_USER:-}}" admin)" || die "linkding 用户名无效。"
        ld_password="$(pick_password "${LINKDING_ADMIN_PASSWORD:-${ADMIN_PASSWORD:-}}" 32)" || die "linkding 密码无效。"
        printf 'LD_SUPERUSER_NAME=%s\nLD_SUPERUSER_PASSWORD=%s\nLD_CSRF_TRUSTED_ORIGINS=https://%s\n' "$ld_user" "$ld_password" "$domain" >"$env_file"
        cred_save linkding ADMIN_USERNAME "$ld_user" ADMIN_PASSWORD "$ld_password"
        ;;
      vaultwarden)
        printf 'VAULT_DOMAIN=https://%s\nSIGNUPS_ALLOWED=true\n' "$domain" >"$env_file"
        ;;
      *) printf 'APP_DOMAIN=%s\n' "$domain" >"$env_file" ;;
    esac
    chmod 0600 "$env_file"
    umask "$_old_umask"
  else
    chmod 0600 "$env_file"
  fi
  tmp="$(mktemp "${dir}/.compose.XXXXXX")"
  [[ -f "${ROOT_DIR}/templates/compose/${APP_ID}.yaml" ]] || die "缺少 Compose 模板：${APP_ID}.yaml"
  cp "${ROOT_DIR}/templates/compose/${APP_ID}.yaml" "$tmp"
  install -m 0640 "$tmp" "$compose_file"
  rm -f "$tmp"
  docker compose --project-name "okkk-${APP_ID}" --project-directory "$dir" -f "$compose_file" config -q
  app_write_caddy "$domain" "127.0.0.1:${port}"
  if ! app_compose_up; then
    caddy_remove "app-${APP_ID}" || true
    die "${APP_NAME} 容器启动失败；已回滚 Caddy 入口，数据目录保留。"
  fi
  app_write_registry "$domain"
  state_set "$APP_ID" installed
  log_info "${APP_NAME} 已启动。访问地址：https://${domain}"
  case "$APP_ID" in
    nezha) app_init_admin nezha "$port" || log_warn "哪吒默认密码 admin/admin 未能自动修改，请立即登录 https://${domain} 修改！" ;;
    vaultwarden) log_warn "请尽快注册账号并启用 TOTP，随后执行：okk vaultwarden signups off（此前任何人都可注册）。" ;;
    memos) app_init_admin memos "$port" || log_warn "请立即注册 Memos 首个账号（自动成为管理员）。" ;;
    kuma) log_warn "请立即访问 https://${domain} 创建 Kuma 管理员（首个访问者即管理员）。" ;;
    linkding) log_info "linkding 账号见：okk creds linkding" ;;
  esac
}

# 为哪吒 / Memos 自动设置管理员账号；已设置过则不改动。密码经环境变量传入。
app_init_admin() {
  local app="$1" port="$2" user password result
  user="$(pick_user "${ADMIN_USER:-}" admin)" || return 1
  password="$(pick_password "${ADMIN_PASSWORD:-}" 24)" || return 1
  result="$(
    APP_USER="$user" APP_PASSWORD="$password" python3 - "$app" "http://127.0.0.1:$port" <<'PY'
import json, os, sys, time, urllib.error, urllib.request
app, base = sys.argv[1:]
user, password = os.environ['APP_USER'], os.environ['APP_PASSWORD']
def call(path, body=None, headers=None):
    req = urllib.request.Request(base + path, data=None if body is None else json.dumps(body).encode(),
                                 headers={'Content-Type': 'application/json', **(headers or {})})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.load(r), r.headers
for attempt in range(30):
    try:
        if app == 'memos':
            profile, _ = call('/api/instance/profile')
        else:
            data, headers = call('/api/v1/login', {'username': 'admin', 'password': 'admin'})
        break
    except (OSError, ValueError):
        if attempt == 29:
            raise
        time.sleep(2)
if app == 'memos':
    if not profile.get('needsSetup'):
        print('unchanged'); sys.exit()
    call('/api/users', {'username': user, 'password': password})
else:
    if not data.get('success'):
        print('unchanged'); sys.exit()
    cookies = [c.split(';')[0] for c in headers.get_all('Set-Cookie') or []]
    csrf = next(c.split('=', 1)[1] for c in cookies if c.startswith('nz-csrf='))
    token = data['data']['token']
    out, _ = call('/api/v1/profile', {'original_password': 'admin', 'new_password': password,
                                      'new_username': user, 'reject_password': False},
                  {'Authorization': 'Bearer ' + token, 'Cookie': '; '.join(cookies), 'X-CSRF-Token': csrf})
    if not out.get('success'):
        sys.exit(out.get('error') or 'profile update failed')
print('set')
PY
  )" || return 1
  if [[ "$result" == set ]]; then
    cred_save "$app" ADMIN_USERNAME "$user" ADMIN_PASSWORD "$password"
    log_info "$app 管理员账号已设置：okk creds $app"
  else
    log_info "$app 已初始化过，账号保持不变。"
  fi
}

app_status() {
  local dir
  dir="$(app_dir)"
  if [[ -f "$(app_compose_file)" ]] && command -v docker >/dev/null 2>&1; then
    docker compose --project-name "okkk-${APP_ID}" --project-directory "$dir" -f "$(app_compose_file)" ps
    local running
    running="$(docker compose --project-name "okkk-${APP_ID}" --project-directory "$dir" -f "$(app_compose_file)" ps --status running --services 2>/dev/null || true)"
    if [[ -z "$running" ]]; then
      log_warn "${APP_ID} 没有运行中的容器。"
      return 1
    fi
  else
    printf '%s: not installed\n' "$APP_ID"
    return 1
  fi
}

app_uninstall() {
  local dir
  dir="$(app_dir)"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] docker compose --project-name okkk-%s down (preserve data)\n' "$APP_ID"
    printf '[dry-run] remove managed Caddy fragment app-%s and app registry; preserve %s and credentials\n' "$APP_ID" "$dir"
    state_set "$APP_ID" removed
    return 0
  fi
  if [[ -f "$(app_compose_file)" ]]; then
    if command -v docker >/dev/null 2>&1; then
      docker compose --project-name "okkk-${APP_ID}" --project-directory "$dir" -f "$(app_compose_file)" down || log_warn "容器停止失败，请人工检查；继续移除入口与登记。"
    else
      log_warn "未检测到 Docker，跳过容器停止。"
    fi
  fi
  caddy_remove "app-${APP_ID}" || log_warn "Caddy 片段移除失败，请人工检查。"
  rm -f -- "$APP_REGISTRY_DIR/$APP_ID.env"
  state_set "$APP_ID" removed
  log_warn "${APP_NAME} 已下线；数据、Compose 文件和凭据保留在 ${dir}。"
}
