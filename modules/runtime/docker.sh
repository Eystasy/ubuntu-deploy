#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail

# shellcheck disable=SC2034
MOD_ID="docker"
MOD_NAME="Docker Engine"
MOD_CATEGORY="runtime"
MOD_DEPS=()
MOD_MEM_MB=0
MOD_PORTS=""
MOD_MULTI=0
DOCKER_REPO="https://download.docker.com/linux/ubuntu"
DOCKER_DAEMON_CONFIG="${DOCKER_DAEMON_CONFIG:-/etc/docker/daemon.json}"

mod_installed() { command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; }
mod_status() {
  if command -v docker >/dev/null 2>&1; then
    docker version --format 'Docker Engine: {{.Server.Version}}' 2>/dev/null || true
    docker compose version 2>/dev/null || true
    systemctl is-active docker 2>/dev/null || true
  else printf 'Docker: not installed\n'; fi
}

docker_validate_existing_config() {
  local target="$DOCKER_DAEMON_CONFIG"
  [[ -e "$target" ]] || return 0
  python3 - "$target" <<'PY'
import json, sys
with open(sys.argv[1], encoding='utf-8') as f: data = json.load(f)
if not isinstance(data, dict): raise SystemExit('daemon.json 顶层必须是 JSON object')
if 'log-opts' in data and not isinstance(data['log-opts'], dict): raise SystemExit('daemon.json log-opts 必须是 object')
PY
}

docker_write_daemon_config() {
  local target="$DOCKER_DAEMON_CONFIG" tmp
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] merge daemon.json: log-driver=json-file, max-size=10m, max-file=3 (preserve existing keys)\n'
    return 0
  fi
  install -d -m 0755 "$(dirname "$target")"
  if [[ -e "$target" ]] && ! python3 -m json.tool "$target" >/dev/null 2>&1; then
    die "现有 $target 不是有效 JSON；为保护用户配置，拒绝覆盖。"
  fi
  backup_file "$target"
  tmp="$(mktemp "$(dirname "$target")/.daemon.XXXXXX")"
  python3 - "$target" "$tmp" <<'PY'
import json, os, sys
src, dst = sys.argv[1:]
try:
    with open(src, encoding='utf-8') as f: data = json.load(f)
except FileNotFoundError:
    data = {}
if not isinstance(data, dict): raise SystemExit('daemon.json 顶层必须是 JSON object')
# 强制 json-file + 10m x 3（验收要求）；其他未知字段原样保留。
# 若原 driver 是 journald 等，保留 max-size/max-file 会让 daemon 启动失败。
data['log-driver'] = 'json-file'
opts = data.setdefault('log-opts', {})
if not isinstance(opts, dict): raise SystemExit('daemon.json log-opts 必须是 object')
opts['max-size'] = '10m'
opts['max-file'] = '3'
with open(dst, 'w', encoding='utf-8') as f: json.dump(data, f, indent=2); f.write('\n')
os.chmod(dst, 0o644)
PY
  install -m 0644 "$tmp" "$target"
  rm -f "$tmp"
}

docker_config_is_current() {
  local target="$DOCKER_DAEMON_CONFIG"
  [[ -f "$target" ]] || return 1
  python3 - "$target" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding='utf-8') as f: data = json.load(f)
except Exception:
    raise SystemExit(1)
opts = data.get('log-opts') if isinstance(data, dict) else None
ok = data.get('log-driver') == 'json-file' and isinstance(opts, dict) and opts.get('max-size') == '10m' and opts.get('max-file') == '3'
raise SystemExit(0 if ok else 1)
PY
}

mod_install() {
  local codename arch key_tmp repo_file
  if [[ "$OKKK_DRY_RUN" != 1 ]]; then
    [[ "$(
      # shellcheck source=/dev/null
      . /etc/os-release 2>/dev/null
      printf '%s' "${ID:-}"
    )" == ubuntu && "$(
      # shellcheck source=/dev/null
      . /etc/os-release 2>/dev/null
      printf '%s' "${VERSION_ID:-}"
    )" == 24.04 ]] || die "Docker 模块正式安装当前只支持 Ubuntu 24.04。"
  fi
  command -v apt-get >/dev/null 2>&1 || die "需要 apt-get。"
  if [[ "$OKKK_DRY_RUN" != 1 ]]; then docker_validate_existing_config || die "现有 Docker daemon.json 格式无效；未执行包安装。"; fi
  if mod_installed; then
    log_info "Docker Engine 与 Compose 插件已安装；检查并补齐日志限制。"
    # 重跑幂等：已安装且日志配置已达标时，不重复 apt、不重启 Docker（避免中断容器）。
    if [[ "$OKKK_DRY_RUN" != 1 ]] && docker_config_is_current && systemctl is-active --quiet docker; then
      log_info "Docker 已就绪且 daemon.json 日志限制已达标，跳过重复安装。"
      state_set "$MOD_ID" installed
      return 0
    fi
  fi
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    apt_update
    run apt-get install -y ca-certificates curl
    log_info "添加 Docker 官方 APT 源并安装 docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin。"
    docker_write_daemon_config
    run systemctl enable --now docker
    state_set "$MOD_ID" installed
    return 0
  fi
  install -d -m 0755 /etc/apt/keyrings
  if [[ ! -s /etc/apt/keyrings/docker.asc ]]; then
    key_tmp="$(mktemp)"
    curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 "$DOCKER_REPO/gpg" -o "$key_tmp"
    install -m 0644 "$key_tmp" /etc/apt/keyrings/docker.asc
    rm -f "$key_tmp"
  fi
  codename="$(
    # shellcheck source=/dev/null
    . /etc/os-release
    printf '%s' "$VERSION_CODENAME"
  )"
  arch="$(dpkg --print-architecture)"
  repo_file=/etc/apt/sources.list.d/docker.list
  if [[ -e "$repo_file" ]] && ! grep -q 'download.docker.com/linux/ubuntu' "$repo_file"; then
    die "检测到非 Docker 管理的 $repo_file；拒绝覆盖。"
  fi
  local repo_line="deb [arch=$arch signed-by=/etc/apt/keyrings/docker.asc] $DOCKER_REPO $codename stable"
  if [[ ! -e "$repo_file" ]] || ! grep -qxF "$repo_line" "$repo_file"; then
    backup_file "$repo_file"
    printf '%s\n' "$repo_line" >"$repo_file"
    chmod 0644 "$repo_file"
  fi
  apt_update
  DEBIAN_FRONTEND=noninteractive apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  docker_write_daemon_config
  systemctl enable --now docker
  systemctl restart docker
  docker compose version >/dev/null
  state_set "$MOD_ID" installed
  log_info "Docker Engine、Buildx 与 Compose 插件已就绪。应用容器必须将对外发布端口绑定到 127.0.0.1。"
}

mod_uninstall() {
  die "Docker 自动卸载已禁用：可能存在应用容器与持久化数据。请先逐个卸载应用并备份 /var/lib/docker。"
}
