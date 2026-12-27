#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail
# shellcheck disable=SC2034
MOD_ID=ssh-hardening
MOD_NAME='SSH 密钥登录加固'
MOD_CATEGORY=tools
MOD_DEPS=()
MOD_MEM_MB=0
MOD_PORTS=''
MOD_MULTI=0
SSH_HARDEN_FILE="${SSH_HARDEN_FILE:-/etc/ssh/sshd_config.d/00-okkk-hardening.conf}"
SSH_HARDEN_BACKUP="${SSH_HARDEN_BACKUP:-/var/lib/okkk-deploy/backup/ssh-hardening}"

ssh_hardening_rollback() {
  [[ "$EUID" -eq 0 || "$OKKK_DRY_RUN" == 1 ]] || die 'SSH 回滚需要 root。'
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] restore previous SSH config %s and validate/reload sshd\n' "$SSH_HARDEN_FILE"
    return
  fi
  [[ -f "$SSH_HARDEN_BACKUP/original" || -f "$SSH_HARDEN_BACKUP/was-absent" ]] || die '没有 SSH 加固备份记录，拒绝修改配置。'
  if [[ -f "$SSH_HARDEN_BACKUP/original" ]]; then
    cp -a "$SSH_HARDEN_BACKUP/original" "$SSH_HARDEN_FILE"
  else rm -f "$SSH_HARDEN_FILE"; fi
  sshd -t || die '回滚后 sshd -t 仍失败；请检查 sshd 配置。'
  if ! systemctl reload ssh 2>/dev/null && ! systemctl reload sshd; then die 'SSH 配置已恢复，但服务 reload 失败，请检查 sshd。'; fi
  rm -f "$SSH_HARDEN_BACKUP/original" "$SSH_HARDEN_BACKUP/was-absent"
  state_set ssh-hardening removed
  log_info 'SSH 加固配置已回滚。'
}
mod_install() {
  [[ "$EUID" -eq 0 || "$OKKK_DRY_RUN" == 1 ]] || die 'SSH 加固需要 root。'
  if [[ "$OKKK_DRY_RUN" != 1 ]]; then command -v sshd >/dev/null 2>&1 || die '未找到 sshd。'; fi
  local keys="${SSH_AUTHORIZED_KEYS:-/root/.ssh/authorized_keys}" answer
  if [[ "$OKKK_DRY_RUN" != 1 ]]; then [[ -s "$keys" ]] || die "未发现非空 authorized_keys：$keys。先配置 SSH 公钥并验证密钥登录。"; fi
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    printf '[dry-run] verify authorized_keys (when running on VPS); require exact confirmation SSH-KEY-LOGIN-TESTED after a separate key-login test; backup existing drop-in; write PasswordAuthentication no + PermitRootLogin prohibit-password; sshd -t; reload ssh\n'
    return
  fi
  log_warn '请保持当前 SSH 会话不关闭，并在另一个新终端窗口成功使用密钥登录。'
  read -r -p '确认新窗口密钥登录成功后，输入 SSH-KEY-LOGIN-TESTED：' answer
  [[ "$answer" == SSH-KEY-LOGIN-TESTED ]] || die '未确认新窗口密钥登录，未修改 SSH 配置。'
  # 主配置未 Include drop-in 目录时，加固文件不会生效，先确认。
  if [[ -f /etc/ssh/sshd_config ]] && ! grep -Eq '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/' /etc/ssh/sshd_config; then
    die "/etc/ssh/sshd_config 未 Include /etc/ssh/sshd_config.d/，加固 drop-in 不会生效；请先人工确认。"
  fi
  install -d -m 0700 "$SSH_HARDEN_BACKUP"
  # 重跑时保留首次备份，否则回滚会恢复成已加固的配置。
  if [[ ! -f "$SSH_HARDEN_BACKUP/original" && ! -f "$SSH_HARDEN_BACKUP/was-absent" ]]; then
    if [[ -e "$SSH_HARDEN_FILE" ]]; then cp -a "$SSH_HARDEN_FILE" "$SSH_HARDEN_BACKUP/original"; else
      : >"$SSH_HARDEN_BACKUP/was-absent"
    fi
  fi
  install -d -m 0755 "$(dirname "$SSH_HARDEN_FILE")"
  cat >"$SSH_HARDEN_FILE" <<'CONF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
CONF
  chmod 0644 "$SSH_HARDEN_FILE"
  if ! sshd -t; then
    ssh_hardening_rollback
    die 'sshd -t 验证失败，已回滚。'
  fi
  if ! systemctl reload ssh 2>/dev/null && ! systemctl reload sshd; then
    ssh_hardening_rollback || true
    die 'SSH 服务 reload 失败，配置已尝试回滚。'
  fi
  local effective
  effective="$(sshd -T 2>/dev/null || true)"
  if ! grep -qx 'passwordauthentication no' <<<"$effective"; then
    ssh_hardening_rollback || true
    die 'sshd 实际生效值仍允许密码登录，已回滚；请检查其他 sshd 配置。'
  fi
  state_set ssh-hardening installed
  log_warn 'SSH 密码登录已关闭；请立即在另一个新终端再次确认密钥登录成功，保留当前会话。'
}
mod_status() {
  if [[ -f "$SSH_HARDEN_FILE" ]]; then
    printf 'SSH hardening: configured\n'
    sshd -T 2>/dev/null | grep -E '^(passwordauthentication|permitrootlogin) ' || true
  else printf 'SSH hardening: not-configured\n'; fi
}
mod_uninstall() { ssh_hardening_rollback; }
