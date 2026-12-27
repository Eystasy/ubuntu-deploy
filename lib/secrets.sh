#!/usr/bin/env bash
set -Eeuo pipefail

gen_password() {
  local length="${1:-32}"
  if ! [[ "$length" =~ ^[0-9]{1,3}$ ]] || ! ((10#$length >= 16 && 10#$length <= 128)); then
    echo "密码长度必须为 16-128" >&2
    return 2
  fi
  length=$((10#$length))
  openssl rand -hex "$(((length + 1) / 2))" | cut -c1-"$length"
}

# 预设密码：只允许在 .env / compose / PHP 单引号中都安全的字符。
valid_preset_password() { [[ "$1" =~ ^[A-Za-z0-9!@#%^*()_+=.,:?~-]{8,64}$ ]]; }
valid_preset_user() { [[ "$1" =~ ^[A-Za-z][A-Za-z0-9_-]{2,31}$ ]]; }

# 有预设就用预设（先校验），否则随机生成。用法：pick_password "$预设值" [随机长度]
pick_password() {
  if [[ -n "${1:-}" ]]; then
    valid_preset_password "$1" || {
      echo "预设密码需 8-64 位，且只能用字母、数字和 !@#%^*()_+=.,:?~-" >&2
      return 2
    }
    printf '%s' "$1"
  else
    gen_password "${2:-32}"
  fi
}
pick_user() {
  if [[ -n "${1:-}" ]]; then
    valid_preset_user "$1" || {
      echo "预设用户名需以字母开头，3-32 位字母、数字、_ 或 -" >&2
      return 2
    }
    printf '%s' "$1"
  else
    printf '%s' "$2"
  fi
}

# 用法：cred_save <模块> <键> <值> [<键> <值> ...]；一次调用写一个区块。
cred_save() {
  local module="$1" file="${CRED_FILE:-/root/okkk-credentials.txt}" i
  shift
  local -a pairs=("$@")
  if ((${#pairs[@]} == 0 || ${#pairs[@]} % 2)); then
    echo "凭据必须按键值成对传入" >&2
    return 2
  fi
  for ((i = 0; i < ${#pairs[@]}; i += 2)); do
    [[ "${pairs[i]}" =~ ^[A-Z0-9_]+$ ]] || {
      echo "非法凭据键" >&2
      return 2
    }
  done
  if [[ "${OKKK_DRY_RUN:-0}" == 1 ]]; then
    for ((i = 0; i < ${#pairs[@]}; i += 2)); do
      printf '[dry-run] 保存凭据模块=%s 键=%s 值=****\n' "$module" "${pairs[i]}"
    done
    return 0
  fi
  (
    umask 077
    mkdir -p "$(dirname "$file")"
    touch "$file"
    chmod 0600 "$file"
    {
      printf '## [%s] %s\n' "$module" "$(date -Is)"
      for ((i = 0; i < ${#pairs[@]}; i += 2)); do
        printf '%s=%s\n' "${pairs[i]}" "${pairs[i + 1]}"
      done
    } >>"$file"
  )
}

cred_show() {
  local module="${1:-}" file="${CRED_FILE:-/root/okkk-credentials.txt}"
  [[ "${EUID}" -eq 0 ]] || {
    echo "仅 root 可查看凭据。" >&2
    return 1
  }
  [[ -f "$file" ]] || {
    echo "凭据文件不存在。"
    return 0
  }
  if [[ -n "$module" ]]; then
    awk -v target="## [$module]" 'index($0,target)==1 {show=1; print; next} index($0,"## [")==1 {show=0} show {print}' "$file"
  else
    cat "$file"
  fi
}

cred_remove() {
  local module="$1" key="$2" file tmp
  file="${CRED_FILE:-/root/okkk-credentials.txt}"
  [[ "$key" =~ ^[A-Z0-9_]+$ ]] || {
    echo "非法凭据键" >&2
    return 2
  }
  [[ -f "$file" ]] || return 0
  if [[ "${OKKK_DRY_RUN:-0}" == 1 ]]; then
    printf '[dry-run] 移除凭据模块=%s 键=%s（其他模块凭据保留）\n' "$module" "$key"
    return 0
  fi
  tmp="$(mktemp "$(dirname "$file")/.credentials.XXXXXX")"
  # 只删除目标模块区块内的该键；其他键、其他模块的同名键一律保留。
  awk -v target="## [$module]" -v key="$key" '
    index($0, "## [") == 1 { in_target = (index($0, target) == 1) }
    in_target && index($0, key "=") == 1 { next }
    { print }
  ' "$file" >"$tmp"
  chmod 0600 "$tmp"
  mv -f "$tmp" "$file"
}
