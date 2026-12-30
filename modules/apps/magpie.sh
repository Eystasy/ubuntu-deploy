#!/usr/bin/env bash
# shellcheck disable=SC2034,SC1091
# magpie（Eystasy/magpie）AI 网关 + 网页管理。
set -Eeuo pipefail
MOD_ID=magpie
MOD_NAME='magpie'
MOD_CATEGORY=apps
MOD_DEPS=(docker caddy)
MOD_MEM_MB=250
MOD_PORTS='none'
MOD_MULTI=0
APP_ID=magpie
APP_NAME='magpie'
APP_DOMAIN_VAR=MAGPIE_DOMAIN
APP_PORT=3430
source "${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}/lib/local-app.sh"

MAGPIE_IMAGE="${MAGPIE_IMAGE:-ghcr.io/eystasy/magpie:edge}"
MAGPIE_LOCAL_IMAGE=okkk-magpie:latest
MAGPIE_LEGACY_DIR="${MAGPIE_LEGACY_DIR:-/opt/magpie}"
MAGPIE_LEGACY_KEY="${MAGPIE_LEGACY_KEY:-/root/magpie-gateway-key.txt}"
MAGPIE_LEGACY_CMD="${MAGPIE_LEGACY_CMD:-/usr/local/bin/magpie}"
MAGPIE_BACKUP_DIR="${MAGPIE_BACKUP_DIR:-/var/backups/magpie}"

_magpie_compose() {
  docker compose --project-name okkk-magpie --project-directory "$(app_dir)" -f "$(app_compose_file)" "$@"
}

_magpie_healthy() {
  local i
  for ((i = 0; i < 60; i++)); do
    docker exec okkk-magpie /magpie healthcheck >/dev/null 2>&1 &&
      curl -s -o /dev/null --max-time 2 "http://127.0.0.1:$APP_PORT/" && return 0
    sleep 1
  done
  return 1
}

_magpie_fetch_image() {
  docker pull "$MAGPIE_IMAGE" ||
    die "拉取 $MAGPIE_IMAGE 失败。请确认仓库的 Docker 工作流已成功，且 GHCR 镜像包为 Public。"
  docker tag "$MAGPIE_IMAGE" "$MAGPIE_LOCAL_IMAGE"
}

# 网页密钥只生成一次；域名变化时更新公开地址。
_magpie_write_env() {
  local domain="$1" env_file key=""
  env_file="$(app_env_file)"
  [[ ! -f "$env_file" ]] || key="$(sed -n 's/^MAGPIE_WEB_KEY=//p' "$env_file" | head -n1)"
  [[ -n "$key" ]] || key="$(gen_password 48)"
  # 凭据里还没有这个链接时记录（首次安装、接管旧实例、换域名）。
  if ! grep -qxF "WEB_URL=https://$domain/?k=$key" "${CRED_FILE:-/root/okkk-credentials.txt}" 2>/dev/null; then
    cred_save magpie WEB_URL "https://$domain/?k=$key" API_BASE_URL "https://$domain/v1"
  fi
  (umask 077 && printf 'MAGPIE_WEB_KEY=%s\nMAGPIE_PUBLIC_URL=https://%s\n' "$key" "$domain" >"$env_file")
  chmod 0600 "$env_file"
}

_magpie_gateway_key() {
  local file out key=""
  file="$(app_dir)/gateway-key"
  [[ ! -s "$file" ]] || return 0
  if [[ -s "$MAGPIE_LEGACY_KEY" ]]; then
    key="$(head -n1 "$MAGPIE_LEGACY_KEY")"
  else
    out="$(docker exec okkk-magpie magpie gateway-key add okkk 2>&1)" || true
    key="$(grep -o 'sk-magpie-key-[A-Za-z0-9_-]*' <<<"$out" | head -n1 || true)"
  fi
  if [[ -z "$key" ]]; then
    log_warn "自动生成网关密钥失败，请在网页「网关 → 网关密钥」里添加。"
    return 0
  fi
  (umask 077 && printf '%s\n' "$key" >"$file")
  cred_save magpie GATEWAY_KEY "$key"
}

mod_install() {
  local domain dir data legacy=0 old_domain=""
  # 接管旧实例时沿用原域名。
  if [[ -z "${MAGPIE_DOMAIN:-}" && -f "$MAGPIE_LEGACY_DIR/install.state" ]]; then
    old_domain="$(sed -n 's/^DOMAIN=//p' "$MAGPIE_LEGACY_DIR/install.state" | head -n1)"
    [[ -z "$old_domain" ]] || MAGPIE_DOMAIN="$old_domain"
  fi
  local_app_ask MAGPIE_DOMAIN ai
  domain="$APP_DOMAIN"
  dir="$(app_dir)"
  data="$dir/data"
  log_info "安装计划：magpie；域名 ${domain}；本机端口 ${APP_PORT}；内存上限 512m；数据目录 ${dir}。"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] docker pull %s; render magpie.yaml; port 127.0.0.1:3430:3430\n' "$MAGPIE_IMAGE"
    printf '[dry-run] Caddy reverse_proxy %s -> 127.0.0.1:%s; validate; reload\n' "$domain" "$APP_PORT"
    app_write_registry "$domain"
    state_set magpie installed
    return 0
  fi
  local_app_dns "$domain"
  [[ "$(state_get docker)" == installed ]] || run_module docker install
  local_app_caddy_ready
  if [[ -L "$dir" || -L "$data" ]]; then die "应用目录是符号链接，拒绝操作：$dir"; fi
  install -d -m 0755 "$dir"
  install -d -m 0700 "$data"
  _magpie_fetch_image

  # 接管 magpie 自带 deploy/install.sh 装过的实例：复制数据，原目录保留不动。
  if [[ -d "$MAGPIE_LEGACY_DIR/config" && -z "$(ls -A "$data")" ]]; then
    legacy=1
    log_info "检测到旧实例 $MAGPIE_LEGACY_DIR，停止旧容器并复制数据。"
    docker stop magpie >/dev/null 2>&1 || true
    # 任何一步失败：删掉半成品副本，重新启动旧容器。
    trap '_magpie_compose down >/dev/null 2>&1 || true; rm -rf "$(app_dir)/data" "$(app_env_file)" "$(app_dir)/gateway-key"; docker start magpie >/dev/null 2>&1 || true' EXIT
    cp -a "$MAGPIE_LEGACY_DIR/config/." "$data/"
    if [[ -f "$MAGPIE_LEGACY_DIR/magpie.env" ]]; then install -m 0600 "$MAGPIE_LEGACY_DIR/magpie.env" "$(app_env_file)"; fi
  fi

  if ! docker inspect okkk-magpie >/dev/null 2>&1 && [[ -n "$(ss -ltnH "sport = :$APP_PORT")" ]]; then
    die "端口 $APP_PORT 已被其他程序占用（如有手动创建的 magpie 容器，请先停掉）。"
  fi
  chown -R 65532:65532 "$data" # 镜像内的 nonroot 用户
  _magpie_write_env "$domain"
  install -m 0640 "$ROOT_DIR/templates/compose/magpie.yaml" "$(app_compose_file)"
  _magpie_compose up -d
  _magpie_healthy || die "magpie 启动失败，请查看：docker logs okkk-magpie"
  # 公网入口建立之前生成网关密钥。
  _magpie_gateway_key
  local_app_publish magpie "$domain {
    reverse_proxy 127.0.0.1:$APP_PORT {
        flush_interval -1
    }
}"
  if ((legacy)); then
    trap - EXIT
    docker rm magpie >/dev/null 2>&1 || true
    local_app_retire_command "$MAGPIE_LEGACY_CMD" 'magpie-deploy-shortcut'
    log_warn "旧目录 $MAGPIE_LEGACY_DIR 保留未删，确认数据无误后可自行删除。"
  fi
  app_write_registry "$domain"
  state_set magpie installed
  log_info "magpie 已启动：https://${domain}（带密钥的访问链接和 API Key：okk creds magpie）"
}

mod_update() {
  local old new archive
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] docker pull %s; backup data; recreate container; roll back on failure\n' "$MAGPIE_IMAGE"
    return 0
  fi
  [[ -f "$(app_compose_file)" ]] || die "magpie 尚未安装。"
  old="$(docker image inspect -f '{{.Id}}' "$MAGPIE_LOCAL_IMAGE" 2>/dev/null || true)"
  _magpie_fetch_image # 下载期间旧版本照常运行
  new="$(docker image inspect -f '{{.Id}}' "$MAGPIE_LOCAL_IMAGE")"
  if [[ "$old" == "$new" ]] && _magpie_healthy; then
    log_info "magpie 已经是最新版本。"
    return 0
  fi
  install -d -m 0700 "$MAGPIE_BACKUP_DIR"
  archive="$MAGPIE_BACKUP_DIR/magpie-$(date +%F-%H%M%S).tar.gz"
  _magpie_compose stop
  (umask 077 && tar -C "$(app_dir)" --exclude=data/cache -czf "$archive" data .env) || {
    _magpie_compose start
    die "备份失败，未更新。"
  }
  log_info "更新前备份：$archive"
  if _magpie_compose up -d && _magpie_healthy; then
    [[ -z "$old" || "$old" == "$new" ]] || docker rmi -f "$old" >/dev/null 2>&1 || true
    log_info "magpie 更新完成。"
    return 0
  fi
  [[ -n "$old" ]] || die "新版本启动失败：docker logs okkk-magpie"
  docker tag "$old" "$MAGPIE_LOCAL_IMAGE"
  _magpie_compose up -d --force-recreate
  die "新版本启动失败，已换回旧镜像。数据备份：$archive"
}

mod_status() { app_status; }
mod_uninstall() { app_uninstall; }
