#!/usr/bin/env bash
# shellcheck disable=SC2034,SC1091
set -Eeuo pipefail
MOD_ID=newapi
MOD_NAME='New API'
MOD_CATEGORY=apps
MOD_DEPS=(docker caddy)
MOD_MEM_MB=250
MOD_PORTS='none'
MOD_MULTI=0
APP_ID=newapi
APP_NAME='New API'
APP_DOMAIN_VAR=NEWAPI_DOMAIN
APP_PORT=3000
source "${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}/lib/local-app.sh"

NEWAPI_RELEASE="${NEWAPI_RELEASE:-https://github.com/Eystasy/new-api/releases/download/image}"
NEWAPI_IMAGE=okkk-newapi:latest
NEWAPI_LEGACY_DIR="${NEWAPI_LEGACY_DIR:-/opt/new-api}"
NEWAPI_BACKUP_DIR="${NEWAPI_BACKUP_DIR:-/var/backups/new-api}"

_newapi_compose() {
  docker compose --project-name okkk-newapi --project-directory "$(app_dir)" -f "$(app_compose_file)" "$@"
}

_newapi_healthy() {
  local i
  for ((i = 0; i < 90; i++)); do
    curl -fs -o /dev/null --max-time 2 "http://127.0.0.1:$APP_PORT/api/status" && return 0
    sleep 1
  done
  return 1
}

# 下载、校验并载入 Actions 编译的镜像，打上固定标签。
_newapi_fetch_image() (
  [[ "$(uname -m)" == x86_64 ]] || die "Eystasy/new-api 目前只编译了 x86_64 镜像。"
  dir="$(mktemp -d /var/tmp/okkk-newapi.XXXXXX)"
  trap 'rm -rf "$dir"' EXIT
  for file in new-api-amd64.tar.gz version.txt SHA256SUMS; do
    curl -fL --retry 3 "$NEWAPI_RELEASE/$file" -o "$dir/$file" ||
      die "下载 $file 失败。请确认仓库 Actions 的 my-image 已运行成功。"
  done
  (cd "$dir" && sha256sum --check --status SHA256SUMS) || die "镜像校验失败（可能正在发布，请稍后重试）。"
  rev="$(cat "$dir/version.txt")"
  [[ "$rev" =~ ^[A-Za-z0-9._-]+$ ]] || die "version.txt 内容异常。"
  docker load -i "$dir/new-api-amd64.tar.gz" >/dev/null
  docker tag "new-api-custom:$rev" "$NEWAPI_IMAGE"
  log_info "镜像已载入：new-api-custom:$rev"
)

_newapi_write_env() {
  local env_file domain="$1" secret
  env_file="$(app_env_file)"
  if [[ ! -f "$env_file" ]]; then
    secret="$(gen_password 64)"
    (umask 077 && printf 'TZ=Asia/Shanghai\nSESSION_SECRET=%s\n' "$secret" >"$env_file")
  fi
  sed -i '/^SESSION_COOKIE_/d' "$env_file"
  printf 'SESSION_COOKIE_SECURE=true\nSESSION_COOKIE_TRUSTED_URL=https://%s\n' "$domain" >>"$env_file"
  chmod 0600 "$env_file"
}

# 公网入口建立之前创建管理员，避免被别人抢先初始化。
_newapi_init_admin() {
  local user password result base="http://127.0.0.1:$APP_PORT"
  result="$(curl -fsS --max-time 10 "$base/api/setup")" || die "无法读取 New API 初始化状态（尚未对外开放）。"
  if python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin)["data"]["status"] else 1)' <<<"$result"; then
    log_info "New API 已初始化，保留现有管理员。"
    return 0
  fi
  user="$(pick_user "${ADMIN_USER:-}" admin)" || die "ADMIN_USER 无效。"
  if ((${#user} > 12)); then user='admin'; fi # New API 限制用户名 12 位
  password="$(pick_password "${ADMIN_PASSWORD:-}" 16)" || die "ADMIN_PASSWORD 无效。"
  # 密码经环境变量和标准输入传递，不出现在进程参数里。
  result="$(U="$user" P="$password" python3 -c 'import json,os; p=os.environ["P"]; print(json.dumps({"username":os.environ["U"],"password":p,"confirmPassword":p,"SelfUseModeEnabled":True,"DemoSiteEnabled":False}))' |
    curl -fsS --max-time 30 -H 'Content-Type: application/json' --data-binary @- "$base/api/setup")" || result=''
  python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin).get("success") else 1)' <<<"$result" 2>/dev/null ||
    die "自动创建 New API 管理员失败（尚未对外开放）：$result"
  cred_save newapi ADMIN_USERNAME "$user" ADMIN_PASSWORD "$password"
  log_info "New API 管理员已创建：okk creds newapi"
}

mod_install() {
  local domain dir data legacy=0
  local_app_ask NEWAPI_DOMAIN api
  domain="$APP_DOMAIN"
  dir="$(app_dir)"
  data="$dir/data"
  log_info "安装计划：New API；域名 ${domain}；本机端口 ${APP_PORT}；内存上限 512m；数据目录 ${dir}。"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] download image from %s; docker load; render newapi.yaml; ports 127.0.0.1:3000:3000\n' "$NEWAPI_RELEASE"
    printf '[dry-run] Caddy reverse_proxy %s -> 127.0.0.1:%s; validate; reload\n' "$domain" "$APP_PORT"
    app_write_registry "$domain"
    state_set newapi installed
    return 0
  fi
  local_app_dns "$domain"
  [[ "$(state_get docker)" == installed ]] || run_module docker install
  local_app_caddy_ready
  if [[ -L "$dir" || -L "$data" ]]; then die "应用目录是符号链接，拒绝操作：$dir"; fi
  install -d -m 0755 "$dir"
  install -d -m 0700 "$data"
  _newapi_fetch_image

  # 接管 Eystasy/new-api 安装脚本装过的实例：复制数据，原目录保留不动。
  if [[ -d "$NEWAPI_LEGACY_DIR/data" && -z "$(ls -A "$data")" ]]; then
    legacy=1
    log_info "检测到旧实例 $NEWAPI_LEGACY_DIR，停止旧容器并复制数据。"
    docker stop new-api >/dev/null 2>&1 || true
    # 任何一步失败：删掉半成品副本，重新启动旧容器。
    trap '_newapi_compose down >/dev/null 2>&1 || true; rm -rf "$(app_dir)/data" "$(app_env_file)"; docker start new-api >/dev/null 2>&1 || true' EXIT
    cp -a "$NEWAPI_LEGACY_DIR/data/." "$data/"
    if [[ -f "$NEWAPI_LEGACY_DIR/app.env" ]]; then install -m 0600 "$NEWAPI_LEGACY_DIR/app.env" "$(app_env_file)"; fi
  fi

  if ! docker inspect okkk-newapi >/dev/null 2>&1 && [[ -n "$(ss -ltnH "sport = :$APP_PORT")" ]]; then
    die "端口 $APP_PORT 已被其他程序占用（如是手动创建的 new-api 容器，请先停掉）。"
  fi
  _newapi_write_env "$domain"
  install -m 0640 "$ROOT_DIR/templates/compose/newapi.yaml" "$(app_compose_file)"
  _newapi_compose up -d
  _newapi_healthy || die "New API 启动失败，请查看：docker logs okkk-newapi"
  if ((legacy)); then
    trap - EXIT
    docker rm new-api >/dev/null 2>&1 || true
    local_app_retire_command /usr/local/bin/newapi 'Eystasy/new-api'
  fi
  _newapi_init_admin
  local_app_publish newapi "$domain {
    encode zstd gzip
    reverse_proxy 127.0.0.1:$APP_PORT {
        flush_interval -1
    }
}"
  app_write_registry "$domain"
  state_set newapi installed
  log_info "New API 已启动：https://${domain}（账号：okk creds newapi）"
}

mod_update() {
  local old new archive
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] download newapi image; backup data; recreate container; roll back on failure\n'
    return 0
  fi
  [[ -f "$(app_compose_file)" ]] || die "New API 尚未安装。"
  old="$(docker image inspect -f '{{.Id}}' "$NEWAPI_IMAGE" 2>/dev/null || true)"
  _newapi_fetch_image # 下载期间旧版本照常运行
  new="$(docker image inspect -f '{{.Id}}' "$NEWAPI_IMAGE")"
  if [[ "$old" == "$new" ]] && _newapi_healthy; then
    log_info "New API 已经是最新版本。"
    return 0
  fi
  install -d -m 0700 "$NEWAPI_BACKUP_DIR"
  archive="$NEWAPI_BACKUP_DIR/new-api-$(date +%F-%H%M%S).tar.gz"
  _newapi_compose stop
  (umask 077 && tar -C "$(app_dir)" -czf "$archive" data .env) || {
    _newapi_compose start
    die "备份失败，未更新。"
  }
  log_info "更新前备份：$archive"
  if _newapi_compose up -d && _newapi_healthy; then
    # 只保留当前镜像，旧版本清掉避免占满磁盘。
    [[ -z "$old" || "$old" == "$new" ]] || docker rmi -f "$old" >/dev/null 2>&1 || true
    log_info "New API 更新完成。"
    return 0
  fi
  [[ -n "$old" ]] || die "新版本启动失败：docker logs okkk-newapi"
  docker tag "$old" "$NEWAPI_IMAGE"
  _newapi_compose up -d --force-recreate
  die "新版本启动失败，已换回旧镜像。数据备份：$archive"
}

mod_status() { app_status; }
mod_uninstall() { app_uninstall; }
