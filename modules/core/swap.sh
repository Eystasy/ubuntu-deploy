#!/usr/bin/env bash
# shellcheck disable=SC2034
set -Eeuo pipefail

# shellcheck disable=SC2034
MOD_ID="swap"
MOD_NAME="Swap"
MOD_CATEGORY="core"
MOD_DEPS=()
MOD_MEM_MB=0
MOD_PORTS=""
MOD_MULTI=0

_swap_active_bytes() {
  if command -v swapon >/dev/null 2>&1; then
    local out
    out="$(swapon --show --bytes --noheadings --raw 2>/dev/null || true)"
    awk '{s += $3} END {print s+0}' <<<"$out"
  else printf '0\n'; fi
}

_swap_target_gb() {
  local ram_kb disk_kb ram_gb target disk_gb
  ram_kb="$(awk '/MemTotal:/ {print $2}' /proc/meminfo)"
  disk_kb="$(df -Pk / | awk 'NR==2 {print $4}')"
  # 内存向上取整到整 G 再乘 2，总量总是偶数：1G→2G，2G→4G，4G→8G。
  ram_gb=$(((ram_kb + 1048575) / 1048576))
  target=$((ram_gb * 2))
  ((target > 8)) && target=8
  # 磁盘上限：已有 Swap + 剩余空间的 20%，向下取偶数。
  disk_gb=$((($(_swap_active_bytes) / 1024 + disk_kb / 5 + 524288) / 1048576))
  disk_gb=$((disk_gb / 2 * 2))
  ((disk_gb < target)) && target="$disk_gb"
  ((target < 2)) && target=2
  printf '%s\n' "$target"
}

_swap_size_text() { # MiB -> 3G / 3584M
  if (($1 % 1024 == 0)); then printf '%sG' $(($1 / 1024)); else printf '%sM' "$1"; fi
}

_swap_create_file() {
  local file="$1" mb="$2" fs_type="$3"
  if [[ "$fs_type" == btrfs || "$fs_type" == zfs ]] || ! fallocate -l "$(_swap_size_text "$mb")" "$file" 2>/dev/null; then
    rm -f "$file"
    dd if=/dev/zero of="$file" bs=1M count="$mb" status=progress || return 1
  fi
  chmod 0600 "$file" || return 1
  mkswap "$file" || return 1
  swapon "$file"
}

# 保留标记块里已有的条目，避免追加第二个文件时丢掉第一个。
_swap_fstab_entries() {
  local fstab="$1" new="$2"
  {
    [[ ! -f "$fstab" ]] || awk -v new="$new" '
      $0 == "# BEGIN okkk:swap" {inside=1; next}
      $0 == "# END okkk:swap" {inside=0}
      inside && $1 != new {print}
    ' "$fstab"
    printf '%s none swap sw 0 0\n' "$new"
  }
}

# 系统自带的 Swap 文件若没写进 fstab，重启后会丢，总量就对不上了：单独登记，卸载时不会删它。
_swap_persist_existing() {
  local fstab="${SWAP_FSTAB:-/etc/fstab}" file type content=""
  command -v swapon >/dev/null 2>&1 || return 0
  while read -r file type _; do
    [[ "$type" == file && -f "$file" ]] || continue
    awk -v f="$file" '$1 == f && $3 == "swap" {found = 1} END {exit !found}' "$fstab" 2>/dev/null && continue
    content+="${content:+$'\n'}$file none swap sw 0 0"
  done < <(swapon --show --noheadings --raw 2>/dev/null || true)
  [[ -n "$content" ]] || return 0
  log_info "现有 Swap 未设置开机启用，写入 $fstab。"
  # 保留此前登记过的条目。
  content="$(awk '$0 == "# BEGIN okkk:swap-existing" {inside = 1; next} $0 == "# END okkk:swap-existing" {inside = 0} inside' "$fstab" 2>/dev/null)"$'\n'"$content"
  block_write "$fstab" swap-existing "${content#$'\n'}"
}

mod_installed() { (($(_swap_active_bytes) > 0)); }
mod_status() { swapon --show 2>/dev/null || log_info "无活动 Swap 或 swapon 不可用。"; }

mod_install() {
  local target_gb active_bytes active_mb target_bytes needed_mb needed swap_file fs_type sysctl_file fstab_content existing_block candidate
  target_gb="${SWAP_SIZE_GB:-$(_swap_target_gb)}"
  if ! valid_int_range "$target_gb" 1 8; then
    log_err "SWAP_SIZE_GB 必须为 1–8 的整数。"
    return 2
  fi
  target_gb=$((10#$target_gb))
  target_bytes=$((target_gb * 1073741824))
  active_bytes="$(_swap_active_bytes)"
  # Swap 文件可用大小比名义值略小，留 64MiB 容差，避免已有 4G 时误判不足再追加。
  if ((active_bytes + 67108864 >= target_bytes)); then
    active_mb=$(((active_bytes + 524288) / 1048576))
    log_info "现有 Swap 约 $(((active_mb + 512) / 1024))G 已达到目标 ${target_gb}G，跳过。"
    if ((((active_mb + 512) / 1024) % 2)); then
      log_info "当前总量是奇数；如是旧版脚本所建，可执行 okk uninstall swap 后再执行 okk 21 重建。"
    fi
    [[ "$OKKK_DRY_RUN" == 1 ]] || _swap_persist_existing
    state_set swap installed
    return 0
  fi
  # 按 MiB 四舍五入现有容量：1G 的 Swap 实际少 4KB，不能因此多建 1G。
  active_mb=$(((active_bytes + 524288) / 1048576))
  needed_mb=$((target_gb * 1024 - active_mb))
  needed="$(_swap_size_text "$needed_mb")"
  if ((active_bytes > 0)); then
    log_warn "检测到现有 Swap 约 $(_swap_size_text "$active_mb")，小于目标 ${target_gb}G；将追加 ${needed}。"
    confirm "追加一个独立 Swap 文件（不会覆盖现有 Swap）？" y || {
      log_info "按要求跳过 Swap 扩容。"
      return 0
    }
  fi
  swap_file=""
  for candidate in /swapfile /swapfile.okkk /swapfile.okkk2 /swapfile.okkk3; do
    if [[ ! -e "$candidate" ]]; then
      swap_file="$candidate"
      break
    fi
  done
  if [[ -z "$swap_file" ]]; then
    log_err "候选 Swap 文件均已存在且未确认归属；为避免覆盖，停止。"
    return 1
  fi
  fs_type="$(findmnt -n -o FSTYPE / 2>/dev/null || true)"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    log_info "目标 Swap: ${target_gb}G；本次创建: ${needed} ($swap_file)；文件系统: ${fs_type:-unknown}"
    run fallocate -l "$needed" "$swap_file"
    run chmod 0600 "$swap_file"
    run mkswap "$swap_file"
    run swapon "$swap_file"
  else
    # 在 || / if 中调用时 set -e 失效，所以每步显式返回并清理半成品。
    if ! _swap_create_file "$swap_file" "$needed_mb" "$fs_type"; then
      rm -f "$swap_file"
      log_err "创建 Swap 失败，已删除半成品文件。"
      return 1
    fi
  fi
  sysctl_file="/etc/sysctl.d/99-okkk-swap.conf"
  if [[ -e "$sysctl_file" ]] && ! grep -q '^# Managed by okkk-deploy$' "$sysctl_file"; then
    log_err "拒绝覆盖非 okkk 管理的配置：$sysctl_file"
    return 1
  fi
  backup_file "$sysctl_file"
  if [[ "$OKKK_DRY_RUN" == 1 ]]; then
    log_info "写入 vm.swappiness=10 到 $sysctl_file"
  else
    install -d -m 0755 /etc/sysctl.d
    printf '# Managed by okkk-deploy\nvm.swappiness=10\n' >"$sysctl_file"
    chmod 0644 "$sysctl_file"
  fi
  fstab_content="$(_swap_fstab_entries /etc/fstab "$swap_file")"
  block_write /etc/fstab swap "$fstab_content"
  [[ "$OKKK_DRY_RUN" == 1 ]] || _swap_persist_existing
  run sysctl --system || log_warn "部分内核参数在此机器上无法应用。"
  if [[ "$OKKK_DRY_RUN" == 0 ]]; then
    swapon --show
    free -h
  fi
  state_set swap installed
}

mod_uninstall() {
  local swap_file
  local -a managed_files=()
  if [[ -f /etc/fstab ]]; then
    while IFS= read -r swap_file; do
      [[ "$swap_file" =~ ^/swapfile(\.okkk[0-9]*)?$ ]] || continue
      [[ -f "$swap_file" ]] && managed_files+=("$swap_file")
    done < <(awk '$0=="# BEGIN okkk:swap" {inside=1; next} $0=="# END okkk:swap" {inside=0} inside {print $1}' /etc/fstab)
  fi
  if ((${#managed_files[@]} == 0)); then
    log_info "未找到由 okkk 管理的 Swap 文件，不修改现有 Swap。"
    return 0
  fi
  confirm "停用并移除所有 okkk 管理的 Swap 文件（${managed_files[*]}）？" || return 0
  for swap_file in "${managed_files[@]}"; do
    run swapoff "$swap_file"
    run rm -f "$swap_file"
  done
  block_remove /etc/fstab swap
  if [[ -f /etc/sysctl.d/99-okkk-swap.conf ]] && grep -q '^# Managed by okkk-deploy$' /etc/sysctl.d/99-okkk-swap.conf; then
    backup_file /etc/sysctl.d/99-okkk-swap.conf
    run rm -f /etc/sysctl.d/99-okkk-swap.conf
    run sysctl --system
  fi
  state_set swap removed
}
