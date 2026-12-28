#!/usr/bin/env bash
# New API 与 Notes 共用：域名、Cloudflare 解析、Caddy 入口。
set -Eeuo pipefail

# shellcheck source=lib/docker-app.sh
source "$ROOT_DIR/lib/docker-app.sh"

# 单独安装（未跑过配置向导）时，只补问缺少的域名和 Cloudflare Token。
local_app_ask() { # 域名变量名 默认前缀
  local var="$1" prefix="$2" value token=""
  value="$(app_get_domain "$var" "$prefix")"
  if [[ "$OKKK_DRY_RUN" != 1 && "$OKKK_YES" != 1 && -t 0 ]]; then
    if [[ -z "$value" ]]; then
      value="$(ask "${APP_NAME} 域名" "$prefix.okkk.top")"
    fi
    if [[ -z "${CF_API_TOKEN:-}" ]]; then
      printf 'Cloudflare API Token（Edit zone DNS 模板，不是 Global API Key）。回车=跳过，自行添加解析。\n'
      read -r -s -p "粘贴 Token（不回显） " token || true
      printf '\n'
      if [[ -n "$token" ]]; then
        command -v python3 >/dev/null 2>&1 || die "缺少 python3。"
        cf_token_ok "$token" "$value" || die "该 Token 无法访问 $value 所在区域（令牌错误、权限不足或网络问题）。"
        cfg_set CF_API_TOKEN "$token"
        export CF_API_TOKEN="$token"
      fi
    fi
  fi
  [[ -n "$value" ]] || die "请设置 $var 或 BASE_DOMAIN。"
  app_valid_domain "$value" || die "域名格式无效：$value"
  printf -v "$var" '%s' "$value"
  export "${var?}"
  [[ "$OKKK_DRY_RUN" == 1 ]] || cfg_set "$var" "$value"
  APP_DOMAIN="$value"
}

# 解析缺失时自动添加；已指向别处时，交互确认后才改。
local_app_dns() {
  local domain="$1" ip records
  app_domain_preflight "$domain"
  [[ "$OKKK_DRY_RUN" != 1 ]] || return 0
  ip="$(curl -4 -fsS --max-time 10 https://api.ipify.org)" || return 0
  records="$(dig +short A "$domain" @1.1.1.1 | tr '\n' ' ')"
  [[ " $records " != *" $ip "* ]] || return 0
  log_warn "$domain 当前解析到 ${records:-无记录}，本机是 $ip。证书需要直接指向本机（Cloudflare 选「仅 DNS」）。"
  if [[ -n "${CF_API_TOKEN:-}" && "$OKKK_YES" != 1 && -t 0 ]] && yesno "把这条记录改为指向本机？" n; then
    CF_DNS_OVERWRITE=1 deploy_cloudflare_dns "$ip" "$domain" || die "修改解析失败。"
  fi
}

local_app_caddy_ready() {
  if [[ "$OKKK_DRY_RUN" != 1 ]] && systemctl is-active --quiet nginx; then
    die "本机正在运行 Nginx，与 Caddy 争用 80/443。请先停用：systemctl disable --now nginx"
  fi
  [[ "$(state_get caddy)" == installed ]] || run_module caddy install
}

# 旧安装脚本留下的同域名片段会让 caddy_add 拒绝写入：先改名，失败再还原。
local_app_publish() { # 旧片段名 内容
  local legacy="$CADDY_CONF_DIR/$1.caddy" content="$2" moved=0
  if [[ "$OKKK_DRY_RUN" != 1 && -f "$legacy" ]]; then
    mv -f "$legacy" "$legacy.pre-okkk"
    moved=1
  fi
  if ! caddy_add "app-$APP_ID" "$content"; then
    ((!moved)) || mv -f "$legacy.pre-okkk" "$legacy"
    die "${APP_NAME} 的 Caddy 配置写入失败。"
  fi
}

# 旧的快捷菜单命令仍按旧目录操作，接管后移走。
local_app_retire_command() { # 文件 特征串
  [[ -f "$1" ]] && grep -q "$2" "$1" || return 0
  mv -f "$1" "$1.pre-okkk"
  log_warn "旧快捷命令 $(basename "$1") 已停用（改名为 $1.pre-okkk），以后请用 okk 管理。"
}
