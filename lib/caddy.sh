#!/usr/bin/env bash
set -Eeuo pipefail

CADDY_CONF_DIR="${CADDY_CONF_DIR:-/etc/caddy/conf.d}"
CADDY_MAIN_FILE="${CADDY_MAIN_FILE:-/etc/caddy/Caddyfile}"

caddy_validate_reload() {
  command -v caddy >/dev/null 2>&1 || {
    log_err "Caddy 未安装。"
    return 1
  }
  # 本函数在 "if !" 中被调用，set -e 不生效，必须显式返回。
  run caddy validate --config "$CADDY_MAIN_FILE" --adapter caddyfile || return 1
  run systemctl reload caddy || return 1
}

caddy_add() {
  local name="$1" content="$2" target tmp domain existing previous=""
  [[ "$name" =~ ^[a-zA-Z0-9_.-]+$ ]] || {
    log_err "非法 Caddy 片段名"
    return 2
  }
  target="$CADDY_CONF_DIR/$name.caddy"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] caddy fragment %s -> %s; validate; reload\n' "$name" "$target"
    return 0
  fi
  if ! grep -Fq "import $CADDY_CONF_DIR/*.caddy" "$CADDY_MAIN_FILE" &&
    ! { [[ "$CADDY_CONF_DIR" == "$(dirname "$CADDY_MAIN_FILE")/conf.d" ]] && grep -Eq '^[[:space:]]*import[[:space:]]+conf\.d/\*(\.caddy)?[[:space:]]*$' "$CADDY_MAIN_FILE"; }; then
    log_err "主 Caddyfile 缺少 import $CADDY_CONF_DIR/*.caddy；为避免站点片段未生效，已停止。"
    return 1
  fi
  install -d -m 0755 "$CADDY_CONF_DIR"
  tmp="$(mktemp)"
  printf '# managed by okkk-deploy\n%s\n' "$content" >"$tmp"
  domain="$(awk 'NF && $1 !~ /^#/ {gsub(/[,{]/,"",$1); print $1; exit}' "$tmp")"
  for existing in "$CADDY_CONF_DIR"/*.caddy; do
    [[ -f "$existing" && "$existing" != "$target" ]] || continue
    if grep -Eq "^[[:space:]]*${domain//./\.}([[:space:]{]|$)" "$existing"; then
      rm -f "$tmp"
      log_err "域名 $domain 已被片段 $(basename "$existing") 使用。"
      return 1
    fi
  done
  if [[ -e "$target" ]]; then
    grep -q '^# managed by okkk-deploy$' "$target" || {
      rm -f "$tmp"
      log_err "拒绝覆盖非 okkk 管理的片段: $target"
      return 1
    }
    backup_file "$target"
    previous="$(mktemp)"
    cp -a "$target" "$previous"
  fi
  install -m 0644 "$tmp" "$target"
  rm -f "$tmp"
  if ! caddy_validate_reload; then
    if [[ -n "$previous" ]]; then mv -f "$previous" "$target"; else rm -f "$target"; fi
    log_err "Caddy 验证/重载失败，已恢复原片段。"
    return 1
  fi
  [[ -z "$previous" ]] || rm -f "$previous"
}

caddy_remove() {
  local name="$1" target
  [[ "$name" =~ ^[a-zA-Z0-9_.-]+$ ]] || return 2
  target="$CADDY_CONF_DIR/$name.caddy"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] remove Caddy fragment %s; validate; reload; preserve other fragments\n' "$target"
    return 0
  fi
  [[ -f "$target" ]] || {
    log_info "Caddy 片段不存在：$target"
    return 0
  }
  grep -q '^# managed by okkk-deploy$' "$target" || {
    log_err "拒绝删除非 okkk 管理的片段: $target"
    return 1
  }
  backup_file "$target"
  local previous
  previous="$(mktemp)"
  cp -a "$target" "$previous"
  rm -f "$target"
  if ! caddy_validate_reload; then
    mv -f "$previous" "$target"
    log_err "Caddy 移除片段后验证失败，已恢复原片段。"
    return 1
  fi
  rm -f "$previous"
}
