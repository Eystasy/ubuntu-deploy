#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail

# shellcheck disable=SC2034
MOD_ID="hysteria2"
MOD_NAME="Hysteria2"
MOD_CATEGORY="apps"
MOD_DEPS=()
MOD_MEM_MB=40
MOD_PORTS="udp:8443 udp:20000:40000"
MOD_MULTI=0
HY2_INSTALL_URL="https://get.hy2.sh/"
HY2_CONFIG="/etc/hysteria/config.yaml"
HY2_PORT_CONFIG="${HY2_PORT:-}"
HY2_HOP_START_CONFIG="${HY2_HOP_START:-}"
HY2_HOP_END_CONFIG="${HY2_HOP_END:-}"
HY2_DOMAIN_CONFIG="${HY2_DOMAIN:-}"
HY2_STATE_FILE="${STATE_DIR:-/var/lib/okkk-deploy/state}/hysteria2.env"
HY2_SAVED_DOMAIN=""
HY2_SAVED_PORT=""
HY2_SAVED_HOP_START=""
HY2_SAVED_HOP_END=""
if [[ -r "$HY2_STATE_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$HY2_STATE_FILE"
fi
HY2_PORT="${HY2_PORT_CONFIG:-${HY2_SAVED_PORT:-8443}}"
HY2_HOP_START="${HY2_HOP_START_CONFIG:-${HY2_SAVED_HOP_START:-20000}}"
HY2_HOP_END="${HY2_HOP_END_CONFIG:-${HY2_SAVED_HOP_END:-40000}}"
HY2_DOMAIN="${HY2_DOMAIN_CONFIG:-${HY2_SAVED_DOMAIN:-}}"
HY2_BEFORE_RULES="${HY2_BEFORE_RULES:-/etc/ufw/before.rules}"

mod_installed() {
  local units
  command -v hysteria >/dev/null 2>&1 || return 1
  units="$(systemctl list-unit-files hysteria-server.service --no-legend 2>/dev/null || true)"
  grep -q hysteria-server <<<"$units"
}
mod_status() {
  if command -v hysteria >/dev/null 2>&1; then
    hysteria version 2>/dev/null || true
    systemctl is-active hysteria-server 2>/dev/null || true
    ss -ulnp 2>/dev/null | grep -E "(:${HY2_PORT}[[:space:]])" || true
  else printf 'Hysteria2: not installed\n'; fi
}

hy2_nat_install() {
  local file="$HY2_BEFORE_RULES" port="$HY2_PORT" start="$HY2_HOP_START" end="$HY2_HOP_END"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] backup %s; insert marked UDP %s:%s REDIRECT -> %s in nat PREROUTING; ufw reload with rollback\n' "$file" "$start" "$end" "$port"
    return 0
  fi
  [[ -f "$file" ]] || die "UFW before.rules 不存在：$file；请先安装并启用 UFW。"
  backup_file "$file"
  python3 - "$file" "$port" "$start" "$end" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1]); text = p.read_text(); port, start, range_end = sys.argv[2:]
begin = '# BEGIN okkk:hysteria2-nat'; marker_end = '# END okkk:hysteria2-nat'
if text.count(begin) > 1 or text.count(marker_end) > 1: raise SystemExit('发现重复的 Hysteria2 NAT 标记，拒绝修改')
block = f'{begin}\n-A PREROUTING -p udp --dport {start}:{range_end} -j REDIRECT --to-ports {port}\n{marker_end}'
if begin in text:
    before, rest = text.split(begin, 1); _, after = rest.split(marker_end, 1)
    text = before + block + after
elif '*nat' in text:
    pos = text.index('*nat') + len('*nat')
    commit = text.find('COMMIT', pos)
    if commit < 0: raise SystemExit('现有 nat 表缺少 COMMIT，拒绝修改')
    section = text[pos:commit]
    if ':PREROUTING ' not in section:
        text = text[:pos] + '\n:PREROUTING ACCEPT [0:0]' + text[pos:]
        commit = text.find('COMMIT', pos)
    text = text[:commit] + block + '\n' + text[commit:]
else:
    text = '*nat\n:PREROUTING ACCEPT [0:0]\n' + block + '\nCOMMIT\n\n' + text
p.write_text(text)
PY
  if ! ufw reload; then
    log_err "UFW reload 失败，恢复备份。"
    local latest
    latest="$(find "${BACKUP_DIR:-/var/lib/okkk-deploy/backup}" -maxdepth 1 -name 'before.rules.*' -type f -printf '%T@ %p\n' | sort -nr | head -n1 | cut -d' ' -f2- || true)"
    [[ -n "$latest" ]] && cp -a "$latest" "$file"
    ufw reload || true
    return 1
  fi
}

hy2_nat_remove() {
  local file="$HY2_BEFORE_RULES"
  [[ -f "$file" ]] || return 0
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] remove marked Hysteria2 NAT rule and reload UFW\n'
    return 0
  fi
  backup_file "$file"
  python3 - "$file" <<'PY'
import pathlib, sys
p=pathlib.Path(sys.argv[1]); lines=p.read_text().splitlines(); out=[]; skip=False
for line in lines:
    if line == '# BEGIN okkk:hysteria2-nat':
        if skip: raise SystemExit('nested Hysteria2 NAT markers')
        skip=True; continue
    if line == '# END okkk:hysteria2-nat':
        if not skip: raise SystemExit('orphan Hysteria2 NAT end marker')
        skip=False; continue
    if not skip: out.append(line)
if skip: raise SystemExit('unterminated Hysteria2 NAT marker')
p.write_text('\n'.join(out)+'\n')
PY
  ufw reload
}

hy2_dns_preflight() {
  local domain="$1" resolved public_ip
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    log_info "dry-run：跳过 Hysteria2 域名 DNS 检查。"
    return 0
  fi
  command -v dig >/dev/null 2>&1 || die "缺少 dig/dnsutils；请先安装。"
  resolved="$(dig +short A "$domain" | awk '/^[0-9.]+$/ {print}' | sort -u)"
  [[ -n "$resolved" ]] || die "$domain 没有 A 记录；请先配置 DNS。"
  public_ip="$(curl -4 -fsS --connect-timeout 5 --max-time 10 https://api.ipify.org 2>/dev/null || true)"
  if [[ -z "$public_ip" ]] || ! grep -qxF "$public_ip" <<<"$resolved"; then
    die "$domain 的 A 记录 [${resolved//$'\n'/ }] 与本机公网 IPv4 [$public_ip] 不一致。"
  fi
}

# 输出 okkk 不管理的顶层配置段（outbounds、acl、bandwidth 等）。
hy2_extra_sections() {
  awk '
    /^[A-Za-z]/ { keep = !($0 ~ /^(listen|tls|auth|masquerade):/) }
    keep && !/^[[:space:]]*$/ { print }
  ' "$1"
}
hy2_warp_sections() {
  local d domains="${WARP_DOMAINS:-openai.com,chatgpt.com,oaistatic.com,oaiusercontent.com,anthropic.com,claude.ai}"
  printf 'outbounds:\n  - name: direct\n    type: direct\n  - name: warp\n    type: socks5\n    socks5:\n      addr: 127.0.0.1:%s\nacl:\n  inline:\n' "${WARP_PORT:-40000}"
  for d in ${domains//,/ }; do
    [[ "$d" =~ ^[A-Za-z0-9.-]+$ ]] || die "WARP_DOMAINS 含无效域名：$d"
    printf '    - warp(suffix:%s)\n' "$d"
  done
  printf '    - direct(all)'
}

mod_install() {
  local domain="${HY2_DOMAIN:-}" password="" fingerprint cert_tmp key_tmp config_tmp old_config="" had_config=0 cert_created=0
  local cert="/etc/hysteria/server.crt" key="/etc/hysteria/server.key"
  valid_port "$HY2_PORT" || die "HY2_PORT 必须为 1–65535。"
  HY2_PORT=$((10#$HY2_PORT))
  if ! valid_port "$HY2_HOP_START" || ! valid_port "$HY2_HOP_END"; then die "HY2_HOP_START/HY2_HOP_END 范围无效。"; fi
  HY2_HOP_START=$((10#$HY2_HOP_START))
  HY2_HOP_END=$((10#$HY2_HOP_END))
  ((HY2_HOP_START <= HY2_HOP_END)) || die "HY2_HOP_START/HY2_HOP_END 范围无效。"
  ((HY2_PORT < HY2_HOP_START || HY2_PORT > HY2_HOP_END)) || die "HY2_PORT 不得落在端口跳跃范围内。"
  [[ -n "$domain" ]] || domain="$(ask 'Hysteria2 节点域名' "${BASE_DOMAIN:+hs.$BASE_DOMAIN}")"
  [[ "$domain" =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]] || die "请设置有效的 HY2_DOMAIN。"
  dns_auto "$domain"
  hy2_dns_preflight "$domain"
  if [[ "$OKKK_DRY_RUN" != 1 ]]; then
    # 自定义安装时可能还没装基础环境（端口跳跃依赖 UFW）。
    command -v ufw >/dev/null 2>&1 || run_module base install
    command -v ufw >/dev/null 2>&1 || die "Hysteria2 端口跳跃依赖 UFW；请先安装并启用 UFW。"
    [[ -f "$HY2_BEFORE_RULES" ]] || die "找不到 $HY2_BEFORE_RULES；请先安装 UFW。"
  fi
  log_info "安装计划：Hysteria2 官方安装脚本；UDP ${HY2_PORT}；端口跳跃 UDP ${HY2_HOP_START}–${HY2_HOP_END}；自签 TLS 证书；首次生成随机认证密码，重跑保留。"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] download official installer %s to temp file; bash -n; execute\n' "$HY2_INSTALL_URL"
    printf '[dry-run] generate EC P-256 self-signed cert; write root-protected %s\n' "$HY2_CONFIG"
    printf '[dry-run] systemctl enable --now hysteria-server; fw_allow %s/udp and %s:%s/udp\n' "$HY2_PORT" "$HY2_HOP_START" "$HY2_HOP_END"
    hy2_nat_install
    printf '[dry-run] print SHA256 fingerprint and hysteria2 client config (password redacted)\n'
    state_set "$MOD_ID" installed
    return 0
  fi
  [[ "$EUID" -eq 0 ]] || die "Hysteria2 安装必须以 root 执行。"
  if ! mod_installed; then
    config_tmp="$(mktemp /tmp/okkk-hy2-install.XXXXXX.sh)"
    curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors --proto '=https' --proto-redir '=https' --tlsv1.2 "$HY2_INSTALL_URL" -o "$config_tmp"
    bash -n "$config_tmp" || {
      rm -f "$config_tmp"
      die "Hysteria2 官方安装脚本语法检查失败。"
    }
    bash "$config_tmp"
    rm -f "$config_tmp"
  fi
  command -v hysteria >/dev/null 2>&1 || die "Hysteria2 二进制未安装。"
  # 官方安装器会写入示例配置（含 your.domain.net），它可以安全替换；其他手工配置拒绝覆盖。
  if [[ -e "$HY2_CONFIG" ]] && ! grep -q '^# managed by okkk-deploy$' "$HY2_CONFIG" && ! grep -q 'your\.domain\.net' "$HY2_CONFIG"; then
    die "检测到非 okkk 管理的 $HY2_CONFIG；为保护现有配置，拒绝覆盖。"
  fi
  # hysteria 用户必须能进入目录；私钥与配置由 0640 root:hysteria 保护。
  install -d -m 0755 /etc/hysteria
  if [[ -e "$HY2_CONFIG" ]]; then
    backup_file "$HY2_CONFIG"
    old_config="$(mktemp /tmp/okkk-hy2-config-backup.XXXXXX)"
    cp -a "$HY2_CONFIG" "$old_config"
    had_config=1
    password="$(awk '/^  password: / {sub(/^  password: /, ""); print; exit}' "$HY2_CONFIG")"
  fi
  if [[ -n "${HY2_PASSWORD:-}" ]]; then
    [[ "$HY2_PASSWORD" =~ ^[a-zA-Z0-9]{16,128}$ ]] || die "HY2_PASSWORD 需为 16-128 位字母数字。"
    password="$HY2_PASSWORD"
  fi
  [[ "$password" =~ ^[a-zA-Z0-9]{16,128}$ ]] || password="$(gen_password 48)"
  if { [[ -e "$cert" ]] && [[ ! -e "$key" ]]; } || { [[ ! -e "$cert" ]] && [[ -e "$key" ]]; }; then
    die "检测到不完整的 Hysteria2 证书/私钥对；请先人工检查 $cert 与 $key。"
  fi
  if [[ ! -e "$cert" && ! -e "$key" ]]; then
    cert_created=1
    cert_tmp="$(mktemp /etc/hysteria/.server.XXXXXX.crt)"
    key_tmp="$(mktemp /etc/hysteria/.server.XXXXXX.key)"
    openssl req -x509 -nodes -newkey ec:<(openssl ecparam -name prime256v1) -keyout "$key_tmp" -out "$cert_tmp" -subj '/CN=bing.com' -days 36500
    install -m 0644 "$cert_tmp" "$cert"
    install -m 0600 "$key_tmp" "$key"
    rm -f "$cert_tmp" "$key_tmp"
  fi
  if ((cert_created == 1)); then
    if id hysteria >/dev/null 2>&1; then
      chown root:hysteria "$cert" "$key"
      chmod 0640 "$key"
      chmod 0644 "$cert"
    else
      chown root:root "$cert" "$key"
      chmod 0600 "$key"
    fi
  elif id hysteria >/dev/null 2>&1 && ! runuser -u hysteria -- test -r "$key"; then
    die "现有 Hysteria2 私钥对 hysteria 用户不可读；为保护现有权限，未修改证书文件。"
  fi
  config_tmp="$(mktemp /etc/hysteria/.config.XXXXXX)"
  cat >"$config_tmp" <<YAML
# managed by okkk-deploy
listen: :$HY2_PORT

tls:
  cert: $cert
  key: $key

auth:
  type: password
  password: $password

masquerade:
  type: proxy
  proxy:
    url: https://www.bing.com
    rewriteHost: true
YAML
  # 重跑时保留手动添加的分流等配置段；没有自定义分流且启用了 WARP 时自动生成。
  local extra=""
  # 只从 okkk 自己写的配置里保留自定义段；安装器示例里的 acme 段会与 tls 冲突。
  if [[ -n "$old_config" ]] && grep -q '^# managed by okkk-deploy$' "$old_config"; then
    extra="$(hy2_extra_sections "$old_config")"
  fi
  if [[ "$(state_get warp)" == installed ]] && ! grep -Eq '^(outbounds|acl):' <<<"$extra"; then
    extra+="${extra:+$'\n'}$(hy2_warp_sections)"
  fi
  [[ -z "$extra" ]] || printf '\n%s\n' "$extra" >>"$config_tmp"
  if id hysteria >/dev/null 2>&1; then
    chown root:hysteria "$config_tmp"
    chmod 0640 "$config_tmp"
  else
    chown root:root "$config_tmp"
    chmod 0600 "$config_tmp"
  fi
  mv -f "$config_tmp" "$HY2_CONFIG"
  if ! systemctl enable --now hysteria-server; then
    if ((had_config == 1)); then cp -a "$old_config" "$HY2_CONFIG"; fi
    [[ -z "$old_config" ]] || rm -f "$old_config"
    die "Hysteria2 服务启动失败；配置已回滚（若原配置存在）。"
  fi
  systemctl restart hysteria-server
  sleep 2
  if ! systemctl is-active --quiet hysteria-server && ((had_config == 1)); then
    journalctl -u hysteria-server -n 20 --no-pager >&2 || true
    cp -a "$old_config" "$HY2_CONFIG"
    systemctl restart hysteria-server || true
    die "新配置无法启动，已恢复原配置。"
  fi
  [[ -z "$old_config" ]] || rm -f "$old_config"
  systemctl is-active --quiet hysteria-server || die "hysteria-server 未进入 active 状态。"
  fw_allow "$HY2_PORT/udp" hysteria2
  fw_allow "$HY2_HOP_START:$HY2_HOP_END/udp" hysteria2
  hy2_nat_install
  # UDP buffer tuning is isolated and marked; previous file is backed up.
  block_write /etc/sysctl.d/99-okkk-hysteria.conf hysteria2 $'net.core.rmem_max = 16777216\nnet.core.wmem_max = 16777216'
  sysctl --system >/dev/null
  fingerprint="$(openssl x509 -noout -fingerprint -sha256 -in "$cert" | sed 's/.*=//')"
  cred_save hysteria2 \
    AUTH_PASSWORD "$password" \
    CERT_SHA256 "$fingerprint" \
    SERVER_CONFIG "$HY2_CONFIG"
  install -d -m 0700 "$(dirname "$HY2_STATE_FILE")"
  (
    umask 077
    {
      printf 'HY2_SAVED_DOMAIN=%q\n' "$domain"
      printf 'HY2_SAVED_PORT=%q\n' "$HY2_PORT"
      printf 'HY2_SAVED_HOP_START=%q\n' "$HY2_HOP_START"
      printf 'HY2_SAVED_HOP_END=%q\n' "$HY2_HOP_END"
    } >"$HY2_STATE_FILE"
  )
  chmod 0600 "$HY2_STATE_FILE"
  state_set "$MOD_ID" installed
  printf '\nHysteria2 客户端配置（节点域名：%s）：\n' "$domain"
  printf '分享链接（复制到支持 Hysteria2 的客户端）：\n'
  printf 'hysteria2://%s@%s:%s/?mport=%s-%s&insecure=1&pinSHA256=%s&sni=bing.com#hy2-okkk\n\n' "$password" "$domain" "$HY2_PORT" "$HY2_HOP_START" "$HY2_HOP_END" "$fingerprint"
  cat <<CLIENT
server: ${domain}:${HY2_PORT},${HY2_HOP_START}-${HY2_HOP_END}
auth: $password
tls:
  sni: bing.com
  insecure: true
  pinSHA256: "$fingerprint"
transport:
  udp:
    hopInterval: 30s
CLIENT
  log_warn "请在云厂商安全组放行 UDP ${HY2_PORT} 与 UDP ${HY2_HOP_START}–${HY2_HOP_END}；客户端须使用自签证书指纹。"
}

mod_uninstall() {
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] stop hysteria-server; remove managed NAT/sysctl/firewall rules; preserve %s and certificates\n' "$HY2_CONFIG"
    return 0
  fi
  systemctl disable --now hysteria-server 2>/dev/null || true
  hy2_nat_remove
  block_remove /etc/sysctl.d/99-okkk-hysteria.conf hysteria2
  sysctl --system >/dev/null || true
  fw_revoke "$HY2_PORT/udp" hysteria2
  fw_revoke "$HY2_HOP_START:$HY2_HOP_END/udp" hysteria2
  state_set "$MOD_ID" removed
  log_warn "Hysteria2 服务已停止；配置与证书保留。"
}
