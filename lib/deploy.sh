#!/usr/bin/env bash
# 一键部署：配置向导、部署前检查、按顺序执行、汇总结果。
set -Eeuo pipefail

declare -A DEPLOY_APP_PREFIX=([nezha]=up [kuma]=kuma [vaultwarden]=vault [memos]=memo [linkding]=link)
# 可选应用：不随任何安装档位默认安装，用 DEPLOY_NEWAPI / DEPLOY_NOTES / DEPLOY_MAGPIE 开启。

deploy_init_config() {
  [[ -f "$CONFIG_FILE" ]] || install -D -m 0600 "$ROOT_DIR/config.env.example" "$CONFIG_FILE"
}

_wiz() { # KEY 提示 默认值 [secret]
  local key="$1" current="${!1:-$3}" value=""
  if [[ "${4:-}" == secret ]]; then
    read -r -s -p "$2（回车保留/随机生成） " value || true
    printf '\n'
    value="${value:-${!key:-}}"
  else
    value="$(ask "$2" "$current")"
  fi
  [[ -z "$value" ]] || {
    cfg_set "$key" "$value"
    printf -v "$key" '%s' "$value"
  }
}

deploy_wizard() {
  [[ "$EUID" -eq 0 || "$CONFIG_FILE" != /etc/* ]] || die "请用 root 运行。"
  deploy_init_config
  log_info "按回车使用提示里的默认值。域名填 - 表示不安装该项。"
  _wiz_required BASE_DOMAIN "主域名（必填，如 example.com）" valid_domain okkk.top || return 1
  _wiz_required ACME_EMAIL "邮箱（必填，证书与后台账号）" valid_email "admin@$BASE_DOMAIN" || return 1
  _wiz ADMIN_USER "统一管理员用户名" "admin"
  _wiz ADMIN_PASSWORD "统一管理员密码（8 位以上）" "" secret
  [[ -z "${ADMIN_PASSWORD:-}" ]] || valid_preset_password "$ADMIN_PASSWORD" || die "密码不合规则，请重新运行向导。"
  _wiz WP_DOMAIN "WordPress 域名" "www.${BASE_DOMAIN:-}"
  _wiz TYPECHO_DOMAIN "Typecho 域名" "web.${BASE_DOMAIN:-}"
  _wiz XUI_DOMAIN "3x-ui 面板域名" "ui.${BASE_DOMAIN:-}"
  _wiz HY2_DOMAIN "Hysteria2 节点域名" "hs.${BASE_DOMAIN:-}"
  _wiz DEPLOY_WARP "安装 WARP 分流 1/0" "1"
  _wiz DEPLOY_APPS "Docker 应用（逗号分隔，none 不装）" "nezha,kuma,vaultwarden,memos,linkding"
  _wiz DEPLOY_NEWAPI "安装 New API 1/0" "0"
  _wiz NEWAPI_DOMAIN "New API 域名" "api.${BASE_DOMAIN:-}"
  _wiz DEPLOY_NOTES "安装 Notes 备忘录 1/0" "0"
  _wiz NOTES_DOMAIN "Notes 域名" "ns.${BASE_DOMAIN:-}"
  _wiz DEPLOY_MAGPIE "安装 magpie AI 网关 1/0" "0"
  _wiz MAGPIE_DOMAIN "magpie 域名" "ai.${BASE_DOMAIN:-}"
  _wiz DEPLOY_CHECKPAGE "安装环境检测页 1/0" "0"
  _wiz CHECKPAGE_DOMAIN "检测页域名" "check.${BASE_DOMAIN:-}"
  _wiz CF_API_TOKEN "Cloudflare API Token（可自动添加解析）" "" secret
  log_info "已保存到 $CONFIG_FILE（权限 600）。可用 okk 13 检查，okk 14 安装。"
}

valid_domain() { [[ "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]; }
valid_email() { [[ "$1" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,63}$ ]]; }

_wiz_required() { # KEY 提示 校验函数 [默认值]
  local key="$1" current="${!1:-${4:-}}" value hint
  while true; do
    hint=""
    [[ -z "$current" ]] || hint=" [回车=$current]"
    value=""
    if ! read -r -p "$2$hint " value && [[ -z "$value" ]]; then return 1; fi
    value="${value:-$current}"
    "$3" "$value" && break
    log_warn "格式不正确，请重新输入。"
  done
  cfg_set "$key" "$value"
  printf -v "$key" '%s' "$value"
}

# 只读检查令牌能否看到该域名的区域。令牌走环境变量，不进命令行参数。
cf_token_ok() {
  CF_API_TOKEN="$1" PYTHONPATH="$ROOT_DIR/lib" PYTHONDONTWRITEBYTECODE=1 python3 - "$2" <<'PY'
import json, os, sys, urllib.request
from netfallback import prefer_working_family
prefer_working_family('api.cloudflare.com')
parts = sys.argv[1].split('.')
try:
    for i in range(len(parts) - 1):
        req = urllib.request.Request('https://api.cloudflare.com/client/v4/zones?name=' + '.'.join(parts[i:]),
                                     headers={'Authorization': 'Bearer ' + os.environ['CF_API_TOKEN']})
        with urllib.request.urlopen(req, timeout=15) as resp:
            if json.load(resp).get('result'):
                sys.exit(0)
except OSError:
    pass
sys.exit(1)
PY
}

# 引导式：只问域名、邮箱、Cloudflare 令牌，其余使用默认值。
deploy_guided() {
  local token=""
  deploy_init_config
  _wiz_required BASE_DOMAIN "1/3 主域名（如 example.com）" valid_domain okkk.top || return 1
  _wiz_required ACME_EMAIL "2/3 邮箱" valid_email "admin@$BASE_DOMAIN" || return 1
  printf '3/3 Cloudflare API Token：填写后自动添加域名解析。\n'
  printf '    获取：Cloudflare 控制台 → My Profile → API Tokens → Create Token → 模板 “Edit zone DNS”。\n'
  printf '    注意不是 Global API Key。\n'
  while true; do
    token=""
    read -r -s -p "    粘贴 Token（不回显；回车=跳过，之后手动添加解析） " token || true
    printf '\n'
    [[ -n "$token" ]] || {
      log_warn "未设置 Token：安装前请把各子域名的 A 记录手动指向本机。"
      return 0
    }
    cf_token_ok "$token" "$BASE_DOMAIN" && break
    log_warn "该 Token 无法访问 $BASE_DOMAIN（令牌错误、权限不足或网络问题），请重试。"
  done
  cfg_set CF_API_TOKEN "$token"
  CF_API_TOKEN="$token"
  log_info "Token 验证通过。"
}

# 首次使用：先把域名等环境配置好。返回 1 表示用户退出。
deploy_welcome() {
  local choice
  while true; do
    printf '\n'
    printf '第一步：创建环境配置\n'
    printf '  1) 引导式创建（推荐：域名、邮箱、Cloudflare API Token）\n'
    printf '  2) 手动创建（逐项填写，域名和邮箱必填）\n'
    printf '  0) 退出\n'
    choice="$(ask "请选择" "1")"
    case "$choice" in
      1) deploy_guided && return 0 ;;
      2) deploy_wizard && return 0 ;;
      0) return 1 ;;
      *) log_warn "无效选项。" ;;
    esac
    [[ -t 0 ]] || return 1
  done
}

# 返回 0 继续到主菜单；返回 2 表示用户选择退出。
deploy_install_menu() {
  local choice
  while true; do
    printf '\n第二步：选择安装方式\n'
    printf '  1) 一键完整安装（系统优化、网站、节点、Docker 及应用、备份）\n'
    printf '  2) 一键安装（不含 Docker 及其应用）\n'
    printf '  3) 完全自定义（进入主菜单，自己选择要装什么）\n'
    printf '  0) 退出\n'
    choice="$(ask "请选择" "2")"
    case "$choice" in
      1) deploy_set_profile full ;;
      2) deploy_set_profile nodocker ;;
      3)
        log_info "自定义安装建议顺序：2 服务器优化 → 5 代理节点 / 4 网站管理 → 6 应用。依赖会自动安装。"
        return 0
        ;;
      0) return 2 ;;
      *)
        log_warn "无效选项。"
        continue
        ;;
    esac
    deploy_ask_optional DEPLOY_NEWAPI "同时安装 New API（需要 Docker）？"
    deploy_ask_optional DEPLOY_NOTES "同时安装 Notes 备忘录？"
    deploy_ask_optional DEPLOY_MAGPIE "同时安装 magpie AI 网关（需要 Docker）？"
    deploy_ask_optional DEPLOY_CHECKPAGE "同时安装环境检测页？"
    if [[ "${DEPLOY_CHECKPAGE:-0}" == 1 && -t 0 && "${OKKK_YES:-0}" != 1 ]]; then
      _wiz_required CHECKPAGE_DOMAIN "检测页域名" valid_domain "check.${BASE_DOMAIN:-okkk.top}" || return 0
      export CHECKPAGE_DOMAIN
    fi
    deploy_run "" || log_warn "安装未全部完成。"
    return 0
  done
}

deploy_ask_optional() { # KEY 提示
  [[ -t 0 && "${OKKK_YES:-0}" != 1 ]] || return 0
  local value=0 default=n
  [[ "${!1:-0}" != 1 ]] || default=y
  if yesno "$2" "$default"; then value=1; fi
  cfg_set "$1" "$value"
  printf -v "$1" '%s' "$value"
  export "${1?}"
}

deploy_set_profile() {
  deploy_init_config
  cfg_set INSTALL_PROFILE "$1"
  INSTALL_PROFILE="$1"
  if [[ "$1" == full && (-z "${DEPLOY_APPS:-}" || "${DEPLOY_APPS:-}" == none) ]]; then
    DEPLOY_APPS="nezha,kuma,vaultwarden,memos,linkding"
    cfg_set DEPLOY_APPS "$DEPLOY_APPS"
  fi
}

# 自定义安装单个模块时：有 Cloudflare 令牌就先补齐该域名的 A 记录。
dns_auto() {
  local domain="$1" ip i
  [[ "${OKKK_DRY_RUN:-0}" != 1 ]] || return 0
  # 全新系统可能还没有 dig，各模块的 DNS 检查都依赖它。
  if ! command -v dig >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
    apt_update
    DEBIAN_FRONTEND=noninteractive apt-get install -y dnsutils curl ca-certificates
  fi
  [[ -n "${CF_API_TOKEN:-}" ]] || return 0
  ip="$(curl -4 -fsS --max-time 10 https://api.ipify.org)" || return 0
  [[ " $(dig +short A "$domain" @1.1.1.1 2>/dev/null | tr '\n' ' ') " != *" $ip "* ]] || return 0
  log_info "通过 Cloudflare 添加解析：$domain"
  deploy_cloudflare_dns "$ip" "$domain" || {
    log_warn "自动添加解析失败：$domain"
    return 0
  }
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    [[ " $(dig +short A "$domain" @1.1.1.1 2>/dev/null | tr '\n' ' ') " != *" $ip "* ]] || return 0
    sleep 5
  done
}

# 根据配置补全默认值。子进程要能读到，所以 export。
deploy_resolve() {
  local base="${BASE_DOMAIN:-}" app var
  [[ -n "$base" ]] || die "请先设置 BASE_DOMAIN（运行 okk 11 配置向导）。"
  : "${WP_DOMAIN:=www.$base}" "${TYPECHO_DOMAIN:=web.$base}" "${XUI_DOMAIN:=ui.$base}" "${HY2_DOMAIN:=hs.$base}"
  : "${DEPLOY_SWAP:=1}" "${DEPLOY_TRIM:=1}" "${DEPLOY_WARP:=1}" "${DEPLOY_BACKUP:=1}"
  : "${DEPLOY_APPS:=nezha,kuma,vaultwarden,memos,linkding}"
  [[ "$XUI_DOMAIN" != - ]] || DEPLOY_XUI=0
  [[ "$HY2_DOMAIN" != - ]] || DEPLOY_HY2=0
  : "${DEPLOY_XUI:=1}" "${DEPLOY_HY2:=1}"
  [[ "${INSTALL_PROFILE:-}" != nodocker ]] || DEPLOY_APPS=none
  DEPLOY_APPS="${DEPLOY_APPS//,/ }"
  [[ "$DEPLOY_APPS" != none ]] || DEPLOY_APPS=""
  for app in $DEPLOY_APPS; do
    [[ -n "${DEPLOY_APP_PREFIX[$app]:-}" ]] || die "DEPLOY_APPS 中有未知应用：$app"
    var="${app^^}_DOMAIN"
    [[ -n "${!var:-}" ]] || printf -v "$var" '%s' "${DEPLOY_APP_PREFIX[$app]}.$base"
    export "${var?}"
  done
  : "${DEPLOY_NEWAPI:=0}" "${DEPLOY_NOTES:=0}"
  if [[ "$DEPLOY_NEWAPI" == 1 ]]; then : "${NEWAPI_DOMAIN:=api.$base}"; fi
  if [[ "$DEPLOY_NOTES" == 1 ]]; then : "${NOTES_DOMAIN:=ns.$base}"; fi
  [[ "${NEWAPI_DOMAIN:-}" != - ]] || DEPLOY_NEWAPI=0
  [[ "${NOTES_DOMAIN:-}" != - ]] || DEPLOY_NOTES=0
  : "${DEPLOY_MAGPIE:=0}"
  if [[ "$DEPLOY_MAGPIE" == 1 ]]; then : "${MAGPIE_DOMAIN:=ai.$base}"; fi
  [[ "${MAGPIE_DOMAIN:-}" != - ]] || DEPLOY_MAGPIE=0
  export MAGPIE_DOMAIN
  : "${DEPLOY_CHECKPAGE:=0}"
  if [[ "$DEPLOY_CHECKPAGE" == 1 ]]; then : "${CHECKPAGE_DOMAIN:=check.$base}"; fi
  [[ "${CHECKPAGE_DOMAIN:-}" != - ]] || DEPLOY_CHECKPAGE=0
  export CHECKPAGE_DOMAIN
  export WP_DOMAIN TYPECHO_DOMAIN XUI_DOMAIN HY2_DOMAIN NEWAPI_DOMAIN NOTES_DOMAIN
}

deploy_domains() {
  local app var
  [[ "$WP_DOMAIN" == - ]] || printf '%s\n' "$WP_DOMAIN"
  [[ "$TYPECHO_DOMAIN" == - ]] || printf '%s\n' "$TYPECHO_DOMAIN"
  [[ "$DEPLOY_XUI" != 1 ]] || printf '%s\n' "$XUI_DOMAIN"
  [[ "$DEPLOY_HY2" != 1 ]] || printf '%s\n' "$HY2_DOMAIN"
  for app in $DEPLOY_APPS; do
    var="${app^^}_DOMAIN"
    printf '%s\n' "${!var}"
  done
  [[ "${DEPLOY_NEWAPI:-0}" != 1 ]] || printf '%s\n' "$NEWAPI_DOMAIN"
  [[ "${DEPLOY_NOTES:-0}" != 1 ]] || printf '%s\n' "$NOTES_DOMAIN"
  [[ "${DEPLOY_MAGPIE:-0}" != 1 ]] || printf '%s\n' "$MAGPIE_DOMAIN"
  [[ "${DEPLOY_CHECKPAGE:-0}" != 1 ]] || printf '%s\n' "$CHECKPAGE_DOMAIN"
}

# 用 Cloudflare API 添加缺失的 A 记录（DNS only）。已有记录默认不改，CF_DNS_OVERWRITE=1 才改指向。
deploy_cloudflare_dns() {
  local ip="$1"
  shift
  CF_API_TOKEN="$CF_API_TOKEN" CF_DNS_OVERWRITE="${CF_DNS_OVERWRITE:-0}" \
    PYTHONPATH="$ROOT_DIR/lib" PYTHONDONTWRITEBYTECODE=1 python3 - "$ip" "$@" <<'PY'
import json, os, sys, urllib.request
from netfallback import prefer_working_family
prefer_working_family('api.cloudflare.com')
ip, domains = sys.argv[1], sys.argv[2:]
api = 'https://api.cloudflare.com/client/v4'
head = {'Authorization': 'Bearer ' + os.environ['CF_API_TOKEN'], 'Content-Type': 'application/json'}
def call(path, body=None, method=None):
    req = urllib.request.Request(api + path, None if body is None else json.dumps(body).encode(), head, method=method)
    with urllib.request.urlopen(req, timeout=20) as r:
        out = json.load(r)
    if not out.get('success'):
        sys.exit('Cloudflare API: %s' % out.get('errors'))
    return out['result']
for number, domain in enumerate(domains, 1):
    print('  [%d/%d] 检查 %s' % (number, len(domains), domain), flush=True)
    parts, zone = domain.split('.'), None
    for i in range(len(parts) - 1):
        found = call('/zones?name=' + '.'.join(parts[i:]))
        if found:
            zone = found[0]['id']
            break
    if not zone:
        sys.exit('Cloudflare 账号里找不到 %s 的域名区域' % domain)
    records = call('/zones/%s/dns_records?type=A&name=%s' % (zone, domain))
    record = {'type': 'A', 'name': domain, 'content': ip, 'ttl': 60, 'proxied': False}
    if not records:
        call('/zones/%s/dns_records' % zone, record)
        print('  新增 %s -> %s' % (domain, ip))
    elif any(r['content'] != ip or r['proxied'] for r in records):
        if os.environ['CF_DNS_OVERWRITE'] == '1' and len(records) == 1:
            call('/zones/%s/dns_records/%s' % (zone, records[0]['id']), record, 'PUT')
            print('  修改 %s -> %s' % (domain, ip))
        else:
            print('  保留现有记录 %s（如需改指向本机：CF_DNS_OVERWRITE=1）' % domain)
PY
}

deploy_check() {
  local v ip="" domain resolved bad=0 i
  local -a domains=()
  deploy_resolve
  for v in ADMIN_PASSWORD WP_ADMIN_PASSWORD TYPECHO_ADMIN_PASSWORD XUI_PASSWORD XUI_BASIC_PASSWORD LINKDING_ADMIN_PASSWORD; do
    [[ -z "${!v:-}" ]] || valid_preset_password "${!v}" || die "$v 不合规则：8-64 位字母、数字和 !@#%^*()_+=.,:?~-"
  done
  [[ -z "${ADMIN_USER:-}" ]] || valid_preset_user "$ADMIN_USER" || die "ADMIN_USER 需字母开头、3-32 位。"
  [[ -z "${HY2_PASSWORD:-}" || "$HY2_PASSWORD" =~ ^[a-zA-Z0-9]{16,128}$ ]] || die "HY2_PASSWORD 需 16-128 位字母数字。"
  mapfile -t domains < <(deploy_domains)
  for domain in "${domains[@]}"; do
    [[ "$domain" =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]] || die "域名格式不合法：$domain"
  done
  [[ -z "$(printf '%s\n' "${domains[@]}" | sort | uniq -d)" ]] || die "配置里有重复域名。"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] check DNS: %s\n' "${domains[*]}"
    return 0
  fi
  [[ "$EUID" -eq 0 ]] || die "请用 root 运行。"
  if ! command -v dig >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
    apt_update
    DEBIAN_FRONTEND=noninteractive apt-get install -y dnsutils curl ca-certificates
  fi
  ip="$(curl -4 -fsS --max-time 10 https://api.ipify.org)" || die "无法获取本机公网 IPv4。"
  log_info "本机公网 IP：$ip"
  if [[ -n "${CF_API_TOKEN:-}" ]]; then
    log_info "通过 Cloudflare 检查解析记录…"
    deploy_cloudflare_dns "$ip" "${domains[@]}" || die "Cloudflare DNS 设置失败。"
  fi
  [[ "${DEPLOY_SKIP_DNS_CHECK:-0}" != 1 ]] || return 0
  for i in 1 2 3 4 5 6; do
    bad=0
    for domain in "${domains[@]}"; do
      resolved="$(dig +short A "$domain" @1.1.1.1 | paste -sd, -)"
      [[ ",$resolved," == *",$ip,"* ]] || {
        bad=1
        if ((i == 6)) || [[ -z "${CF_API_TOKEN:-}" ]]; then log_warn "DNS 未指向本机：$domain -> ${resolved:-无记录}"; fi
      }
    done
    if ((!bad || i == 6)) || [[ -z "${CF_API_TOKEN:-}" ]]; then break; fi
    log_info "等待 DNS 生效（$i/6）…"
    sleep 20
  done
  ((bad == 0)) || die "请先把以上域名的 A 记录指向 $ip（Cloudflare 选仅 DNS），或设置 DEPLOY_SKIP_DNS_CHECK=1。"
  log_info "检查通过：${#domains[@]} 个域名均指向本机。"
}

deploy_site() { # 名称 类型 域名
  if registry_site_exists "$1"; then
    log_info "站点 $1 已存在，跳过。"
    return 0
  fi
  okk_sub site add --type "$2" --name "$1" --domain "$3" \
    --email "${SITE_ADMIN_EMAIL:-${ACME_EMAIL:-admin@${BASE_DOMAIN}}}" --skip-dns-check
}

# 并行预拉镜像；失败不影响后续（安装时会再拉一次）。
deploy_pull_images() {
  local app image
  [[ "$OKKK_DRY_RUN" != 1 ]] || return 0
  for app in $DEPLOY_APPS; do
    image="$(awk '$1 == "image:" {print $2; exit}' "$ROOT_DIR/templates/compose/$app.yaml")"
    docker pull -q "$image" &
  done
  wait
}

DEPLOY_RESULTS=()
deploy_step() { # 显示名 模块名(可为 -) 命令...
  local label="$1" module="$2" start=$SECONDS rc
  shift 2
  if [[ "$module" != - && "$OKKK_DRY_RUN" != 1 && "$(state_get "$module")" == installed ]]; then
    DEPLOY_RESULTS+=("跳过  $label（已安装）")
    return 0
  fi
  log_info "===== $label ====="
  # 管道左侧不处于 if/|| 中；rc 取左侧命令的退出码。
  set +e
  "$@" 2>&1 | tee -a "$DEPLOY_LOG"
  rc=${PIPESTATUS[0]}
  set -e
  if ((rc == 0)); then
    DEPLOY_RESULTS+=("成功  $label（$((SECONDS - start)) 秒）")
  else
    DEPLOY_RESULTS+=("失败  $label（$((SECONDS - start)) 秒）")
  fi
}

deploy_run() {
  local env_file="${1:-}" app started=$SECONDS failed=0 line
  if [[ -n "$env_file" ]]; then
    [[ -r "$env_file" ]] || die "读不到配置文件：$env_file"
    if [[ "$OKKK_DRY_RUN" != 1 ]]; then
      [[ "$env_file" -ef "$CONFIG_FILE" ]] || install -D -m 0600 "$env_file" "$CONFIG_FILE"
      # 重新启动，让新配置完整生效。
      local -a yes=()
      [[ "$OKKK_YES" != 1 ]] || yes=(--yes)
      exec bash "$ROOT_DIR/okk" "${yes[@]}" deploy
    fi
    load_env_file "$env_file"
  fi
  [[ -n "${BASE_DOMAIN:-}" ]] || deploy_wizard
  deploy_check
  if [[ "${OKKK_YES:-0}" != 1 ]]; then
    printf '将部署：\n'
    deploy_domains | sed 's/^/  /'
    printf '过程中会自动启用防火墙 UFW（先放行 SSH 端口）。\n'
    confirm "开始部署？" y || return 1
  fi
  local OKKK_YES=1 # 仅本次部署自动确认，结束后菜单恢复交互
  export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
  DEPLOY_LOG=/dev/null
  if [[ "$OKKK_DRY_RUN" != 1 ]]; then
    install -d -m 0700 "$LOG_DIR"
    DEPLOY_LOG="$LOG_DIR/deploy-$(date +%Y%m%d-%H%M%S).log"
    (umask 077 && : >"$DEPLOY_LOG")
    export OKKK_APT_STAMP="$LOG_DIR/.apt-stamp"
    rm -f "$OKKK_APT_STAMP"
    # 新机器上后台自动更新常占用 apt 锁，等待而不是报错。
    echo 'DPkg::Lock::Timeout "600";' >/etc/apt/apt.conf.d/99-okkk-lock
  fi
  DEPLOY_RESULTS=()

  [[ "$DEPLOY_SWAP" != 1 ]] || deploy_step "Swap" swap run_module swap
  [[ "$DEPLOY_TRIM" != 1 ]] || deploy_step "服务器精简" trim run_module trim
  deploy_step "基础环境与防火墙" base run_module base
  deploy_step "Caddy" caddy run_module caddy
  if [[ "$WP_DOMAIN$TYPECHO_DOMAIN" != -- ]]; then
    deploy_step "PHP + MariaDB" php-mariadb run_module php-mariadb
  fi
  [[ "$WP_DOMAIN" == - ]] || deploy_step "WordPress $WP_DOMAIN" - deploy_site "${WP_NAME:-www}" wordpress "$WP_DOMAIN"
  [[ "$TYPECHO_DOMAIN" == - ]] || deploy_step "Typecho $TYPECHO_DOMAIN" - deploy_site "${TYPECHO_NAME:-web}" typecho "$TYPECHO_DOMAIN"
  [[ "$DEPLOY_WARP" != 1 ]] || deploy_step "WARP" warp run_module warp
  [[ "$DEPLOY_HY2" != 1 ]] || deploy_step "Hysteria2" hysteria2 run_module hysteria2
  [[ "$DEPLOY_XUI" != 1 ]] || deploy_step "3x-ui + 节点" xui run_module xui
  if [[ -n "$DEPLOY_APPS" ]]; then
    deploy_step "Docker" docker run_module docker
    deploy_step "预拉取应用镜像" - deploy_pull_images
    for app in $DEPLOY_APPS; do deploy_step "$app" "$app" run_module "$app"; done
  fi
  [[ "$DEPLOY_NEWAPI" != 1 ]] || deploy_step "New API $NEWAPI_DOMAIN" newapi run_module newapi
  [[ "$DEPLOY_NOTES" != 1 ]] || deploy_step "Notes $NOTES_DOMAIN" notes run_module notes
  [[ "$DEPLOY_MAGPIE" != 1 ]] || deploy_step "magpie $MAGPIE_DOMAIN" magpie run_module magpie
  [[ "$DEPLOY_CHECKPAGE" != 1 ]] || deploy_step "环境检测页 $CHECKPAGE_DOMAIN" checkpage run_module checkpage
  [[ "$DEPLOY_BACKUP" != 1 ]] || deploy_step "每日备份任务" backup run_module backup
  [[ -z "${BARK_KEY:-}" ]] || deploy_step "Bark 通知" bark run_module bark

  printf '\n========== 部署结果（总计 %d 分 %d 秒）==========\n' $(((SECONDS - started) / 60)) $(((SECONDS - started) % 60))
  for line in "${DEPLOY_RESULTS[@]}"; do
    printf '  %s\n' "$line"
    [[ "$line" != 失败* ]] || failed=1
  done
  deploy_report
  if ((failed)); then
    log_warn "有步骤失败。日志：$DEPLOY_LOG；修复后再次运行 okk 14，已成功的会跳过。"
    return 1
  fi
}

# 按当前配置生成 Hysteria2 分享链接（仅终端显示，不写日志）。
deploy_hy2_link() {
  local cfg=/etc/hysteria/config.yaml password
  [[ -t 1 && -r "$cfg" && -r "$STATE_DIR/hysteria2.env" ]] || return 0
  password="$(awk '/^  password: / {print $2; exit}' "$cfg")"
  # shellcheck source=/dev/null
  (
    source "$STATE_DIR/hysteria2.env"
    printf '\nhysteria2://%s@%s:%s/?mport=%s-%s&insecure=1&pinSHA256=%s&sni=bing.com#hy2-okkk\n' \
      "$password" "$HY2_SAVED_DOMAIN" "$HY2_SAVED_PORT" "$HY2_SAVED_HOP_START" "$HY2_SAVED_HOP_END" \
      "$(openssl x509 -noout -fingerprint -sha256 -in /etc/hysteria/server.crt | sed 's/.*=//')"
  )
}

creds_view() {
  cred_show "${1:-}" || return 1
  [[ -n "${1:-}" && "${1:-}" != hysteria2 ]] || deploy_hy2_link
}

deploy_report() {
  printf '\n账号密码：okk 93    节点链接：okk 54\n云服务商安全组请放行：\n'
  show_ports
  printf '仍需手动：\n'
  printf '  1. Vaultwarden 注册账号后执行 okk vaultwarden signups off（注册前任何人都能注册）\n'
  printf '  2. Uptime Kuma 首次打开时创建管理员（首个访问者即管理员，请尽快）\n'
  printf '  3. 哪吒 Agent 需要在面板里复制安装命令\n'
  printf '  4. 确认密钥能登录后，执行 okk 74 加固 SSH\n'
}
