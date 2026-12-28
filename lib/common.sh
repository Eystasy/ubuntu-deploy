#!/usr/bin/env bash
set -Eeuo pipefail

: "${OKKK_DRY_RUN:=0}"
: "${OKKK_VERBOSE:=0}"
: "${LOG_DIR:=/var/log/okkk-deploy}"

_color() {
  if [[ -t 1 ]]; then printf '\033[%sm' "$1"; fi
}
log_info() { printf '%s[INFO]%s %s\n' "$(_color 32)" "$(_color 0)" "$*"; }
log_warn() { printf '%s[WARN]%s %s\n' "$(_color 33)" "$(_color 0)" "$*" >&2; }
log_err() { printf '%s[ERROR]%s %s\n' "$(_color 31)" "$(_color 0)" "$*" >&2; }
die() {
  log_err "$*"
  exit 1
}

run() {
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run]'
    printf ' %q' "$@"
    printf '\n'
    return 0
  fi
  "$@"
}

ask() {
  local prompt="$1" default="${2:-}" hint=""
  if [[ "${OKKK_YES:-0}" == 1 ]]; then
    printf '%s' "$default"
    return
  fi
  [[ -z "$default" ]] || hint=" [回车=$default]"
  local answer=""
  read -r -p "$prompt$hint " answer || true
  printf '%s' "${answer:-$default}"
}

# 普通 y/n 提问。第二个参数是回车时的默认值（y 或 n）。
yesno() {
  local prompt="$1" default="${2:-n}" answer="" hint="[y=是 / n=否，回车=否]"
  [[ "$default" != y ]] || hint="[y=是 / n=否，回车=是]"
  while true; do
    answer=""
    if ! read -r -p "$prompt $hint " answer && [[ -z "$answer" ]]; then
      return 1 # 输入已关闭：按“否”处理
    fi
    case "${answer:-$default}" in
      y | Y | yes | YES) return 0 ;;
      n | N | no | NO) return 1 ;;
      *) echo "请输入 y 或 n。" >&2 ;;
    esac
  done
}

# 确认型提问：--yes / 一键部署时自动通过。
confirm() {
  [[ "${OKKK_YES:-0}" != 1 ]] || return 0
  yesno "$@"
}

# 影响数据或远程连接的操作：必须完整输入 yes。
confirm_danger() {
  local answer=""
  [[ "${OKKK_YES:-0}" != 1 ]] || return 0
  read -r -p "$1（重要操作：完整输入 yes 确认，回车=取消） " answer || true
  [[ "$answer" == yes || "$answer" == YES ]]
}

# 十进制整数范围校验：拒绝前导零被 Bash 算术当作八进制（如 08 报错、02053 变 1067）。
valid_int_range() {
  local value="$1" min="$2" max="$3"
  [[ "$value" =~ ^[0-9]{1,9}$ ]] || return 1
  ((10#$value >= min && 10#$value <= max))
}
valid_port() { valid_int_range "$1" 1 65535; }

pause() {
  [[ "${OKKK_YES:-0}" == 1 ]] && return 0
  read -r -p "按 Enter 继续..." _ || true
}

backup_file() {
  local file="$1" backup_dir="${BACKUP_DIR:-/var/lib/okkk-deploy/backup}"
  [[ -e "$file" ]] || return 0
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] backup %s -> %s\n' "$file" "$backup_dir"
    return 0
  fi
  mkdir -p "$backup_dir"
  local stamp dest
  stamp="$(date +%Y%m%d-%H%M%S)"
  dest="$backup_dir/$(basename "$file").$stamp"
  [[ ! -e "$dest" ]] || dest="$dest.$$"
  cp -a -- "$file" "$dest"
}

block_write() {
  local file="$1" name="$2" content="$3"
  local begin="# BEGIN okkk:${name}" end="# END okkk:${name}" tmp out mode
  [[ "$name" =~ ^[a-zA-Z0-9_.-]+$ ]] || die "非法标记块名称: $name"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] 更新标记块 %s in %s\n' "$name" "$file"
    return 0
  fi
  mkdir -p "$(dirname "$file")"
  backup_file "$file"
  tmp="$(mktemp "$(dirname "$file")/.okkk-block.XXXXXX")"
  out="$(mktemp "$(dirname "$file")/.okkk-out.XXXXXX")"
  if [[ -f "$file" ]]; then
    awk -v b="$begin" -v e="$end" '
      $0==b {if (skip) exit 3; skip=1; seen=1; next}
      $0==e {if (!skip) exit 4; skip=0; next}
      !skip {print}
      END {if (skip) exit 5}
    ' "$file" >"$tmp" || {
      rm -f "$tmp" "$out"
      die "配置文件 $file 中的 okkk 标记块不完整或嵌套。"
    }
    mode="$(stat -c '%a' "$file")"
  else
    mode=644
    : >"$tmp"
  fi
  # 去掉保留内容末尾的空行，避免每次重跑都多出一行空行（幂等）。
  awk '{ lines[NR] = $0 } END { n = NR; while (n > 0 && lines[n] ~ /^[[:space:]]*$/) n--; for (i = 1; i <= n; i++) print lines[i] }' "$tmp" >"$tmp.trim"
  mv -f "$tmp.trim" "$tmp"
  {
    cat "$tmp"
    [[ ! -s "$tmp" ]] || printf '\n'
    printf '%s\n%s\n%s\n' "$begin" "$content" "$end"
  } >"$out"
  chmod "$mode" "$out"
  if [[ -f "$file" ]]; then chown --reference="$file" "$out" 2>/dev/null || true; fi
  mv -f "$out" "$file"
  rm -f "$tmp"
}

block_remove() {
  local file="$1" name="$2"
  local begin="# BEGIN okkk:${name}" end="# END okkk:${name}" tmp mode
  [[ "$name" =~ ^[a-zA-Z0-9_.-]+$ ]] || die "非法标记块名称: $name"
  [[ -f "$file" ]] || return 0
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] 移除标记块 %s from %s\n' "$name" "$file"
    return 0
  fi
  backup_file "$file"
  tmp="$(mktemp "$(dirname "$file")/.okkk-remove.XXXXXX")"
  awk -v b="$begin" -v e="$end" '
    $0==b {if (skip) exit 3; skip=1; found=1; next}
    $0==e {if (!skip) exit 4; skip=0; next}
    !skip {print}
    END {if (skip) exit 5}
  ' "$file" >"$tmp" || {
    rm -f "$tmp"
    die "配置文件 $file 中的 okkk 标记块不完整或嵌套。"
  }
  mode="$(stat -c '%a' "$file")"
  chmod "$mode" "$tmp"
  chown --reference="$file" "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$file"
}

# 在子 shell 中隔离执行：内部保持 set -Eeuo pipefail，die/失败只返回退出码，
# 不会杀掉菜单或调用方。注意：子 shell 内的变量修改不会传回调用方。
isolated() {
  local rc=0
  set +e
  (
    set -Eeuo pipefail
    trap - ERR EXIT
    "$@"
  )
  rc=$?
  set -e
  return "$rc"
}

on_error() {
  local rc=$?
  log_err "执行失败（退出码 $rc，行号 ${BASH_LINENO[0]:-unknown}）。"
  exit "$rc"
}

# 按字面读取 KEY=VALUE（不执行 shell），密码里的 & ; ( ) 等不会被解释；兼容 Windows 换行。
# 已存在的环境变量优先，空值忽略。
load_env_file() {
  local line key value
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*([A-Z][A-Z0-9_]*)=(.*)$ ]] || continue
    key="${BASH_REMATCH[1]}" value="${BASH_REMATCH[2]}"
    if [[ "$value" =~ ^\"(.*)\"[[:space:]]*(#.*)?$ || "$value" =~ ^\'(.*)\'[[:space:]]*(#.*)?$ ]]; then
      value="${BASH_REMATCH[1]}"
    else
      value="${value%%[[:space:]]#*}"
      value="${value%"${value##*[![:space:]]}"}"
    fi
    [[ -n "$value" && ! -v $key ]] || continue
    printf -v "$key" '%s' "$value"
  done <"$1"
}

# 写入/替换配置文件中的一项。
cfg_set() {
  local key="$1" value="$2" file="${CONFIG_FILE:-/etc/okkk-deploy/config.env}" tmp
  mkdir -p "$(dirname "$file")"
  tmp="$(mktemp "$(dirname "$file")/.config.XXXXXX")"
  [[ ! -f "$file" ]] || grep -v "^${key}=" "$file" >"$tmp" || true
  printf '%s=%s\n' "$key" "$value" >>"$tmp"
  chmod 0600 "$tmp"
  mv -f "$tmp" "$file"
}

# 一键部署期间避免每个模块重复 apt-get update；软件源有变化时仍会刷新。
apt_update() {
  local stamp="${OKKK_APT_STAMP:-}"
  if [[ -n "$stamp" && -s "$stamp" && -z "$(find /etc/apt/sources.list.d /etc/apt/sources.list -newer "$stamp" -print -quit 2>/dev/null)" ]]; then
    return 0
  fi
  run apt-get update || return 1
  [[ -z "$stamp" || "$OKKK_DRY_RUN" == 1 ]] || echo ok >"$stamp"
}
