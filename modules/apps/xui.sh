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
  [[ -n "$domain" ]] || domain="$(ask '3x-ui 面板域名' "${BASE_DOMAIN:+xui.$BASE_DOMAIN}")"
  [[ "$domain" =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]] || die "请设置有效的 XUI_DOMAIN。"
  valid_int_range "$panel_port" 1024 65535 || die "XUI_PANEL_PORT 必须为 1024–65535。"
  panel_port=$((10#$panel_port))
  valid_port "$reality_port" || die "XUI_REALITY_PORT 必须为 1–65535。"
  reality_port=$((10#$reality_port))
  dns_auto "$domain"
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
  log_info "安装计划：3x-ui 官方脚本；面板监听 127.0.0.1:$panel_port；随机 Web 路径；Caddy HTTPS + Basic Auth；默认创建 Reality 与 VMess 节点。"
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
  (mod_nodes) || log_warn "部分节点未创建成功，可稍后用 okk 55 重试。"
  log_info "3x-ui 已安装。建议登录后启用 2FA，并确认云防火墙已放行节点端口（okk 94）。"
}

# 找 Caddy 为该域名签发的证书（多个签发机构时取最新）。首次签发可能要等几十秒。
xui_caddy_cert() {
  local root="${CADDY_DATA_DIR:-/var/lib/caddy/.local/share/caddy}/certificates" found="" i
  for i in {1..18}; do
    found="$(find "$root" -type f -name "$1.crt" -printf '%T@ %p\n' 2>/dev/null | sort -nr | head -n1 | cut -d' ' -f2-)"
    [[ -z "$found" || ! -s "${found%.crt}.key" ]] || {
      printf '%s' "$found"
      return 0
    }
    ((i == 18)) || sleep 5
  done
  return 1
}

# 按 XUI_NODES 创建节点（默认 Reality + VMess），可重复运行。
mod_nodes() {
  local dir="${STATE_DIR:-/var/lib/okkk-deploy/state}" kinds="${XUI_NODES:-reality,vmess}"
  local kind port protos proto token="" cert="" out link rc failed=0 ports_file
  ports_file="$dir/xui-nodes.ports"
  [[ "${XUI_AUTO_REALITY:-1}" == 1 || -n "${XUI_NODES:-}" ]] || kinds=vmess
  kinds="${kinds//,/ }"
  [[ "$kinds" != none ]] || return 0
  for kind in $kinds; do
    [[ "$kind" =~ ^(reality|vmess|vless-ws|trojan|ss2022)$ ]] || die "未知节点类型：$kind"
  done
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] create 3x-ui nodes: %s\n' "$kinds"
    return 0
  fi
  [[ -r "$dir/xui.env" && -x /usr/local/x-ui/x-ui ]] || die "请先安装 3x-ui（okk 51）。"
  # shellcheck source=/dev/null
  source "$dir/xui.env"
  token="$(/usr/local/x-ui/x-ui setting -getApiToken -tokenName okkk 2>/dev/null | awk '/^apiToken:/ {print $2}')"
  [[ -n "$token" ]] || die "无法获取 3x-ui API 令牌。"
  for kind in $kinds; do
    protos=tcp
    case "$kind" in
      reality) port="${XUI_REALITY_PORT:-${XUI_SAVED_REALITY_PORT:-4443}}" ;;
      vmess) port="${XUI_VMESS_PORT:-2087}" ;;
      vless-ws) port="${XUI_VLESS_WS_PORT:-2083}" ;;
      trojan) port="${XUI_TROJAN_PORT:-9443}" ;;
      ss2022)
        port="${XUI_SS_PORT:-8388}"
        protos="tcp udp"
        ;;
    esac
    valid_port "$port" || die "节点端口无效：$port"
    if [[ "$kind" =~ ^(vmess|vless-ws|trojan)$ && -z "$cert" ]]; then
      cert="$(xui_caddy_cert "$XUI_SAVED_DOMAIN")" || {
        log_warn "没有找到 $XUI_SAVED_DOMAIN 的 Caddy 证书，跳过 $kind。请检查解析和 80/443 端口后运行 okk 55。"
        cert=""
        failed=1
        continue
      }
    fi
    rc=0
    out="$(XUI_TOKEN="$token" NODE_CERT="$cert" NODE_KEY="${cert%.crt}.key" \
      python3 "$ROOT_DIR/modules/apps/xui-nodes.py" "http://127.0.0.1:${XUI_SAVED_PANEL_PORT}/${XUI_SAVED_PATH}" \
      "$XUI_SAVED_DOMAIN" "$kind" "$port" "${REALITY_SNI:-www.microsoft.com}")" || rc=$?
    if ((rc != 0)); then
      if ((rc == 3)); then
        log_warn "端口 $port 已被其他入站使用，跳过 $kind。"
      else
        log_warn "$kind 节点创建失败。"
        failed=1
      fi
      continue
    fi
    port="${out%% *}"
    link="${out#* }"
    for proto in $protos; do
      fw_allow "$port/$proto" xui
      grep -qxF "$port/$proto" "$ports_file" 2>/dev/null || printf '%s/%s\n' "$port" "$proto" >>"$ports_file"
    done
    grep -qxF "SHARE_LINK=$link" "${CRED_FILE:-/root/okkk-credentials.txt}" 2>/dev/null ||
      cred_save "xui-$kind" SHARE_LINK "$link"
    log_info "节点 $kind 就绪（端口 $port）："
    # 链接含密钥，只在终端直接显示，避免写进部署日志。
    if [[ -t 1 ]]; then printf '%s\n' "$link"; else log_info "链接请用 okk 54 查看。"; fi
  done
  return "$failed"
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
  local ports_file="${STATE_DIR:-/var/lib/okkk-deploy/state}/xui-nodes.ports" node_port
  if [[ -r "$ports_file" ]]; then
    while IFS= read -r node_port; do fw_revoke "$node_port" xui; done <"$ports_file"
    rm -f "$ports_file"
  fi
  state_set "$MOD_ID" removed
  log_warn "3x-ui 服务已停止；面板数据库、配置与入站数据保留在 /etc/x-ui 和 /usr/local/x-ui。"
}
