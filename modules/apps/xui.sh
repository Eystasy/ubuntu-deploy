#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail

# shellcheck disable=SC2034
MOD_ID="xui"
MOD_NAME="3x-ui + Xray 面板"
MOD_CATEGORY="apps"
MOD_DEPS=("caddy")
MOD_MEM_MB=100
MOD_PORTS="tcp:4443"
MOD_MULTI=0
XUI_INSTALL_REF="${XUI_INSTALL_REF:-v3.9.0}"
[[ "$XUI_INSTALL_REF" =~ ^[A-Za-z0-9._/-]+$ && "$XUI_INSTALL_REF" != *..* ]] || die "XUI_INSTALL_REF 格式无效。"
XUI_INSTALL_URL="https://raw.githubusercontent.com/MHSanaei/3x-ui/${XUI_INSTALL_REF}/install.sh"

mod_installed() {
  local units
  [[ -x /usr/local/x-ui/x-ui ]] || return 1
  units="$(systemctl list-unit-files x-ui.service --no-legend 2>/dev/null || true)"
  grep -q x-ui <<<"$units"
}
mod_status() {
  if [[ -x /usr/local/x-ui/x-ui ]]; then
    /usr/local/x-ui/x-ui setting -show true 2>/dev/null | sed -E 's/(password:).*/\1 ********/; s/(apiToken:).*/\1 ********/' || true
    systemctl is-active x-ui 2>/dev/null || true
  else printf '3x-ui: not installed\n'; fi
}

xui_dns_preflight() {
  local domain="$1" resolved public_ip
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    log_info "dry-run：跳过 3x-ui 域名 DNS 检查。"
    return 0
  fi
  command -v dig >/dev/null 2>&1 || die "缺少 dig/dnsutils；请先安装，不能跳过面板域名 DNS 检查。"
  resolved="$(dig +short A "$domain" | awk '/^[0-9.]+$/ {print}' | sort -u)"
  [[ -n "$resolved" ]] || die "$domain 没有 A 记录；先配置 DNS 再安装面板。"
  public_ip="$(curl -4 -fsS --connect-timeout 5 --max-time 10 https://api.ipify.org 2>/dev/null || true)"
  if [[ -z "$public_ip" ]] || ! grep -qxF "$public_ip" <<<"$resolved"; then
    die "$domain 的 A 记录 [${resolved//$'\n'/ }] 与本机公网 IPv4 [$public_ip] 不一致。"
  fi
}

mod_install() {
  local module_id=xui state_file="${STATE_DIR:-/var/lib/okkk-deploy/state}/xui.env"
  local domain="${XUI_DOMAIN:-}" panel_port="${XUI_PANEL_PORT:-2053}" reality_port="${XUI_REALITY_PORT:-4443}" panel_path="" username="" password="" basic_user="" basic_pass="" hash script_tmp xui_bin caddy_content saved_domain=""
  if [[ -f "$state_file" ]]; then
    # shellcheck disable=SC1090
    source "$state_file"
    saved_domain="${XUI_SAVED_DOMAIN:-}"
    domain="${domain:-$saved_domain}"
    panel_port="${XUI_PANEL_PORT:-${XUI_SAVED_PANEL_PORT:-2053}}"
    reality_port="${XUI_REALITY_PORT:-${XUI_SAVED_REALITY_PORT:-4443}}"
    panel_path="${XUI_SAVED_PATH:-}"
    username="${XUI_SAVED_USERNAME:-}"
    password="${XUI_SAVED_PASSWORD:-}"
    basic_user="${XUI_SAVED_BASIC_USER:-}"
    basic_pass="${XUI_SAVED_BASIC_PASS:-}"
  fi
  [[ -n "$domain" ]] || domain="$(ask '3x-ui 面板域名（需 DNS 指向本机）' '')"
  [[ "$domain" =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]] || die "请设置有效的 XUI_DOMAIN。"
  valid_int_range "$panel_port" 1024 65535 || die "XUI_PANEL_PORT 必须为 1024–65535。"
  panel_port=$((10#$panel_port))
  valid_port "$reality_port" || die "XUI_REALITY_PORT 必须为 1–65535。"
  reality_port=$((10#$reality_port))
  xui_dns_preflight "$domain"
  [[ "$(state_get caddy)" == installed ]] || run_module caddy install
  if [[ -z "$panel_path" || -z "$username" || -z "$password" || -z "$basic_user" || -z "$basic_pass" ]]; then
    panel_path="$(gen_password 24)"
    panel_path="${panel_path//[^a-zA-Z0-9]/}"
    username="$(pick_user "${XUI_USERNAME:-${ADMIN_USER:-}}" "u$(gen_password 17)")" || die "3x-ui 用户名无效。"
    password="$(pick_password "${XUI_PASSWORD:-${ADMIN_PASSWORD:-}}" 36)" || die "3x-ui 密码无效。"
    basic_user="$(pick_user "${XUI_BASIC_USER:-${ADMIN_USER:-}}" "b$(gen_password 17)")" || die "Basic Auth 用户名无效。"
    basic_pass="$(pick_password "${XUI_BASIC_PASSWORD:-${ADMIN_PASSWORD:-}}" 32)" || die "Basic Auth 密码无效。"
  fi
  log_info "安装计划：3x-ui 官方脚本；面板监听 127.0.0.1:$panel_port；随机 Web 路径；Caddy HTTPS + Basic Auth；Reality 入站建议端口 ${reality_port}/tcp。"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] download official installer %s to temp file; review; execute with bash\n' "$XUI_INSTALL_URL"
    printf '[dry-run] x-ui setting -username <random> -password <random> -port %s -webBasePath <random>\n' "$panel_port"
    printf '[dry-run] x-ui setting -listenIP 127.0.0.1; restart x-ui\n'
    printf '[dry-run] caddy basic_auth + reverse_proxy 127.0.0.1:%s for %s\n' "$panel_port" "$domain"
    printf '[dry-run] credentials saved (redacted); fw_allow %s/tcp\n' "$reality_port"
    state_set "$module_id" installed
    return 0
  fi
  [[ "$EUID" -eq 0 ]] || die "3x-ui 安装必须以 root 执行。"
  if [[ -x /usr/local/x-ui/x-ui ]] && ! mod_installed; then
    die "检测到 3x-ui 二进制但未检测到 x-ui.service；请先检查现有安装，拒绝覆盖。"
  fi
  if ! mod_installed && ss -ltnH 2>/dev/null | awk -v port=":${panel_port}" '$4 ~ (port "$") {found=1} END {exit !found}'; then
    die "面板端口 ${panel_port}/tcp 已被占用；请修改 XUI_PANEL_PORT。"
  fi
  if mod_installed; then
    log_warn "检测到现有 3x-ui；不会重新执行安装器或覆盖现有入站配置。将确保面板访问设置与 okkk 登记一致。"
  else
    script_tmp="$(mktemp /tmp/okkk-xui-install.XXXXXX.sh)"
    if ! curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors --proto '=https' --proto-redir '=https' --tlsv1.2 "$XUI_INSTALL_URL" -o "$script_tmp"; then
      rm -f "$script_tmp"
      die "下载 3x-ui 官方安装脚本失败。"
    fi
    bash -n "$script_tmp" || {
      rm -f "$script_tmp"
      die "3x-ui 安装脚本语法检查失败。"
    }
    log_info "以非交互模式运行 3x-ui 官方安装器（${XUI_INSTALL_REF}）。"
    (
      export XUI_NONINTERACTIVE=1 XUI_DB_TYPE=sqlite XUI_SSL_MODE=none XUI_ENABLE_FAIL2BAN=false \
        XUI_USERNAME="$username" XUI_PASSWORD="$password" XUI_PANEL_PORT="$panel_port" XUI_WEB_BASE_PATH="$panel_path"
      if [[ "$XUI_INSTALL_REF" == v* ]]; then bash "$script_tmp" "$XUI_INSTALL_REF"; else bash "$script_tmp"; fi
    ) </dev/null >/var/log/okkk-deploy/xui-install.log 2>&1 || {
      rm -f "$script_tmp"
      die "3x-ui 安装器失败，详见 /var/log/okkk-deploy/xui-install.log"
    }
    chmod 0600 /var/log/okkk-deploy/xui-install.log
    rm -f "$script_tmp"
  fi
  xui_bin=/usr/local/x-ui/x-ui
  [[ -x "$xui_bin" ]] || die "未发现 /usr/local/x-ui/x-ui；上游安装可能未成功。"
  backup_file /etc/x-ui/x-ui.db
  "$xui_bin" setting -username "$username" -password "$password" -port "$panel_port" -webBasePath "$panel_path"
  "$xui_bin" setting -listenIP 127.0.0.1
  systemctl restart x-ui
  sleep 2
  systemctl is-active --quiet x-ui || die "x-ui 服务未正常启动。"
  local listen_out
  listen_out="$(ss -ltn 2>/dev/null || true)"
  grep -Eq "127\.0\.0\.1:${panel_port}[[:space:]]" <<<"$listen_out" || {
    log_err "未确认 3x-ui 仅监听 127.0.0.1:$panel_port；拒绝创建公网代理入口。请检查 x-ui setting -getListen。"
    return 1
  }
  # 密码经 stdin 传入，不进 argv（ps 可见）。
  hash="$(printf '%s\n' "$basic_pass" | caddy hash-password)"
  caddy_content=$(
    cat <<CADDY
${domain} {
    encode zstd gzip
    basic_auth {
        ${basic_user} ${hash}
    }
    reverse_proxy 127.0.0.1:${panel_port}
}
CADDY
  )
  caddy_add "xui-panel" "$caddy_content"
  fw_allow "$reality_port/tcp" xui
  cred_save xui \
    PANEL_URL "https://${domain}/${panel_path}/" \
    PANEL_USERNAME "$username" \
    PANEL_PASSWORD "$password" \
    BASIC_AUTH_USERNAME "$basic_user" \
    BASIC_AUTH_PASSWORD "$basic_pass"
  install -d -m 0700 "$(dirname "$state_file")"
  (
    umask 077
    {
      printf 'XUI_SAVED_DOMAIN=%q\n' "$domain"
      printf 'XUI_SAVED_PANEL_PORT=%q\n' "$panel_port"
      printf 'XUI_SAVED_REALITY_PORT=%q\n' "$reality_port"
      printf 'XUI_SAVED_PATH=%q\n' "$panel_path"
      printf 'XUI_SAVED_USERNAME=%q\n' "$username"
      printf 'XUI_SAVED_PASSWORD=%q\n' "$password"
      printf 'XUI_SAVED_BASIC_USER=%q\n' "$basic_user"
      printf 'XUI_SAVED_BASIC_PASS=%q\n' "$basic_pass"
    } >"$state_file"
  )
  chmod 0600 "$state_file"
  state_set "$module_id" installed
  if [[ "${XUI_AUTO_REALITY:-1}" == 1 ]]; then
    local token link
    token="$("$xui_bin" setting -getApiToken -tokenName okkk 2>/dev/null | awk '/^apiToken:/ {print $2}')"
    if [[ -n "$token" ]] && link="$(XUI_TOKEN="$token" xui_reality_create "http://127.0.0.1:${panel_port}/${panel_path}" "$domain" "$reality_port" "${REALITY_SNI:-www.microsoft.com}")"; then
      if [[ -n "$link" ]]; then
        cred_save xui-reality SHARE_LINK "$link"
        log_info "Reality 入站已自动创建，分享链接：okk creds xui-reality"
      else
        log_info "端口 ${reality_port} 已有入站，保持不变。"
      fi
    else
      log_warn "Reality 入站自动创建失败；请在面板内手动创建（端口 ${reality_port}/tcp）。"
    fi
  fi
  log_info "3x-ui 已安装。建议登录后启用 2FA，并确认云防火墙放行 ${reality_port}/tcp。"
}

# 通过面板 API 创建 VLESS+Reality 入站，成功时输出分享链接。令牌经环境变量传入。
xui_reality_create() {
  python3 - "$@" <<'PY'
import json, os, secrets, sys, time, urllib.parse, urllib.request, uuid
base, host, port, sni = sys.argv[1].rstrip('/'), sys.argv[2], int(sys.argv[3]), sys.argv[4]
head = {'Authorization': 'Bearer ' + os.environ['XUI_TOKEN'], 'Content-Type': 'application/json'}
def call(path, body=None, method=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(base + '/panel/api' + path, data=data, headers=head, method=method)
    with urllib.request.urlopen(req, timeout=20) as r:
        out = json.load(r)
    if not out.get('success'):
        raise SystemExit(out.get('msg') or path + ' failed')
    return out.get('obj')
for attempt in range(10):
    try:
        inbounds = call('/inbounds/list') or []
        break
    except OSError:
        if attempt == 9:
            raise
        time.sleep(2)
if any(i.get('port') == port for i in inbounds):
    sys.exit(0)
keys = call('/server/getNewX25519Cert')
uid, sid = str(uuid.uuid4()), secrets.token_hex(4)
call('/inbounds/add', {
    'remark': 'okkk-reality', 'enable': True, 'listen': '', 'port': port, 'protocol': 'vless',
    'settings': json.dumps({'clients': [{'id': uid, 'email': 'okkk', 'flow': 'xtls-rprx-vision', 'enable': True}], 'decryption': 'none'}),
    'streamSettings': json.dumps({'network': 'tcp', 'security': 'reality', 'tcpSettings': {'header': {'type': 'none'}},
        'realitySettings': {'target': sni + ':443', 'serverNames': [sni], 'privateKey': keys['privateKey'], 'shortIds': [sid],
                            'settings': {'publicKey': keys['publicKey'], 'fingerprint': 'chrome'}}}),
    'sniffing': json.dumps({'enabled': True, 'destOverride': ['http', 'tls', 'quic']}),
})
call('/server/restartXrayService', method='POST')
query = urllib.parse.urlencode({'type': 'tcp', 'security': 'reality', 'pbk': keys['publicKey'], 'fp': 'chrome',
                                'sni': sni, 'sid': sid, 'flow': 'xtls-rprx-vision'})
print(f'vless://{uid}@{host}:{port}?{query}#okkk-reality')
PY
}

mod_uninstall() {
  local reality_port="${XUI_REALITY_PORT:-}"
  if [[ -z "$reality_port" && -r "${STATE_DIR:-/var/lib/okkk-deploy/state}/xui.env" ]]; then
    # shellcheck disable=SC1090
    # shellcheck source=/dev/null
    source "${STATE_DIR:-/var/lib/okkk-deploy/state}/xui.env"
    reality_port="${XUI_SAVED_REALITY_PORT:-4443}"
  fi
  reality_port="${reality_port:-4443}"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] remove managed Caddy xui-panel fragment; disable x-ui; preserve /etc/x-ui and /usr/local/x-ui data\n'
    return 0
  fi
  caddy_remove xui-panel || true
  systemctl disable --now x-ui 2>/dev/null || true
  fw_revoke "$reality_port/tcp" xui
  state_set "$MOD_ID" removed
  log_warn "3x-ui 服务已停止；面板数据库、配置与入站数据保留在 /etc/x-ui 和 /usr/local/x-ui。"
}
