#!/usr/bin/env bats
# Regression tests for bugs found in the M0-M6 review (v1.0.1).
# Note: lib/common.sh defines run(), which shadows bats' run when sourced
# in the test shell; always exercise library code via bash -c subshells.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export OKKK_STATE_DIR="$BATS_TEST_TMPDIR/state"
  export STATE_DIR="$OKKK_STATE_DIR"
  export OKKK_CONFIG_FILE="$BATS_TEST_TMPDIR/no-config"
  export OKKK_LOG_DIR="$BATS_TEST_TMPDIR/log"
  export OKKK_CRED_FILE="$BATS_TEST_TMPDIR/credentials"
  export CRED_FILE="$OKKK_CRED_FILE"
  export SITES_DIR="$BATS_TEST_TMPDIR/sites"
  mkdir -p "$SITES_DIR" "$BATS_TEST_TMPDIR/bin"
}

@test "swap rerun with a full-size swap file does not create another" {
  run bash -c 'cd "$1"; source lib/common.sh; source lib/state.sh; source modules/core/swap.sh
    OKKK_DRY_RUN=1; SWAP_SIZE_GB=4; _swap_active_bytes() { echo $((4 * 1073741824 - 4096)); }
    mod_install' _ "$ROOT"
  [ "$status" -eq 0 ]
  [[ "$output" != *fallocate* ]]
}

@test "swap expansion only creates the missing difference" {
  run bash -c 'cd "$1"; source lib/common.sh; source lib/state.sh; source modules/core/swap.sh
    OKKK_DRY_RUN=1; OKKK_YES=1; SWAP_SIZE_GB=4; _swap_active_bytes() { echo $((2 * 1073741824)); }
    mod_install' _ "$ROOT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"fallocate -l 2G"* ]]
}

@test "swap fstab entries keep the first file when a second is added" {
  printf '# BEGIN okkk:swap\n/swapfile none swap sw 0 0\n# END okkk:swap\n' >"$BATS_TEST_TMPDIR/fstab"
  run bash -c 'source "$1/lib/common.sh"; source "$1/modules/core/swap.sh"; _swap_fstab_entries "$2" /swapfile.okkk' _ "$ROOT" "$BATS_TEST_TMPDIR/fstab"
  [ "$status" -eq 0 ]
  [[ "$output" == *"/swapfile none"* && "$output" == *"/swapfile.okkk none"* ]]
}

@test "base detects every configured SSH port" {
  printf '#!/bin/sh\nprintf "port 22\\nport 2222\\n"\n' >"$BATS_TEST_TMPDIR/bin/sshd"
  printf '#!/bin/sh\n' >"$BATS_TEST_TMPDIR/bin/ss"
  chmod +x "$BATS_TEST_TMPDIR/bin/sshd" "$BATS_TEST_TMPDIR/bin/ss"
  run env PATH="$BATS_TEST_TMPDIR/bin:$PATH" SSH_CONNECTION= bash -c \
    'source "$1/lib/common.sh"; source "$1/lib/state.sh"; source "$1/lib/firewall.sh"; source "$1/modules/core/base.sh"; _base_ssh_ports | tr "\n" " "' _ "$ROOT"
  [ "$status" -eq 0 ]
  [ "$output" = "22 2222 " ]
}

@test "block_write is idempotent and does not grow blank lines" {
  run bash -c 'source "$1/lib/common.sh"; OKKK_DRY_RUN=0; BACKUP_DIR="$2/backups"
    printf "manual\n" >"$2/f.conf"
    block_write "$2/f.conf" test "value"
    block_write "$2/f.conf" test "value"
    block_write "$2/f.conf" test "value"
    cat "$2/f.conf"' _ "$ROOT" "$BATS_TEST_TMPDIR"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^$')" -eq 1 ]
  [ "$(printf '%s\n' "$output" | grep -c '^value$')" -eq 1 ]
}

@test "fw_allow rejects out-of-range and reversed ports" {
  run bash -c 'source "$1/lib/common.sh"; source "$1/lib/firewall.sh"; OKKK_DRY_RUN=1; set +e
    fw_allow 99999/tcp test; echo "rc1=$?"
    fw_allow 40000:20000/udp test; echo "rc2=$?"
    fw_allow 0/tcp test; echo "rc3=$?"
    fw_allow 443/tcp test; echo "rc4=$?"' _ "$ROOT"
  [[ "$output" == *"rc1=2"* && "$output" == *"rc2=2"* && "$output" == *"rc3=2"* && "$output" == *"rc4=0"* ]]
}

@test "credentials use one block per save and can be filtered by module" {
  [ "$EUID" -eq 0 ] || skip "cred_show requires root"
  run bash -c 'source "$1/lib/secrets.sh"
    cred_save site-a K1 one K2 two; cred_save site-b K3 three; cred_show site-a' _ "$ROOT"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^## \[site-a\]' "$CRED_FILE")" -eq 1 ]
  [[ "$output" == *"K2=two"* && "$output" != *"K3=three"* ]]
}

@test "cred_remove deletes only the target key in the target module" {
  run bash -c 'source "$1/lib/secrets.sh"
    cred_save bark BARK_KEY secret OTHER keepme
    cred_save other BARK_KEY alsokeep
    cred_remove bark BARK_KEY
    cat "$CRED_FILE"' _ "$ROOT"
  [ "$status" -eq 0 ]
  [[ "$output" != *"secret"* ]]
  [[ "$output" == *"OTHER=keepme"* && "$output" == *"BARK_KEY=alsokeep"* ]]
}

@test "gen_password and port validation are decimal-safe" {
  run bash -c 'source "$1/lib/common.sh"; source "$1/lib/secrets.sh"; set +e
    gen_password 08 2>/dev/null; echo "rc1=$?"
    [ "$(gen_password 32 | wc -c)" -eq 33 ]; echo "rc2=$?"
    valid_port 02053; echo "rc3=$?"
    valid_port 99999; echo "rc4=$?"' _ "$ROOT"
  [[ "$output" == *"rc1=2"* && "$output" == *"rc2=0"* && "$output" == *"rc3=0"* && "$output" == *"rc4=1"* ]]
}

@test "empty config values do not override environment, --set wins" {
  printf 'BASE_DOMAIN=\nXUI_DOMAIN=\n' >"$BATS_TEST_TMPDIR/config.env"
  run env OKKK_CONFIG_FILE="$BATS_TEST_TMPDIR/config.env" XUI_DOMAIN=ui.example.com \
    bash "$ROOT/okk" --dry-run --yes install xui
  [ "$status" -eq 0 ]
  run env OKKK_CONFIG_FILE="$BATS_TEST_TMPDIR/config.env" \
    bash "$ROOT/okk" --dry-run --yes install xui --set XUI_DOMAIN=set.example.com
  [ "$status" -eq 0 ]
  [[ "$output" == *"set.example.com"* ]]
}

@test "site purge dry-run does not prompt for confirmation" {
  run bash -c 'source "$1/lib/common.sh"; source "$1/lib/registry.sh"
    registry_site_add blog wordpress blog.example.com Blog admin@example.com zh_CN wp_blog u_blog /var/www/blog' _ "$ROOT"
  [ "$status" -eq 0 ]
  run bash "$ROOT/okk" --dry-run site remove blog --purge </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"dry-run"* ]]
}

@test "registry list reports broken entries instead of crashing" {
  printf 'SITE_NAME=broken\n' >"$SITES_DIR/broken.env"
  run bash -c 'source "$1/lib/common.sh"; source "$1/lib/registry.sh"; OKKK_DRY_RUN=1; registry_site_list' _ "$ROOT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"broken"* ]]
}

@test "site enable and redirect-root dry-runs work" {
  run bash -c 'source "$1/lib/common.sh"; source "$1/lib/registry.sh"
    registry_site_add www wordpress www.example.com WWW admin@example.com zh_CN wp_www u_www /var/www/www 1' _ "$ROOT"
  [ "$status" -eq 0 ]
  run bash "$ROOT/okk" --dry-run site enable www
  [ "$status" -eq 0 ]
  run bash "$ROOT/okk" --dry-run --yes site add --type wordpress --name www2 \
    --domain www.example.org --skip-dns-check --redirect-root
  [ "$status" -eq 0 ]
}

@test "typecho fragment allows the browser installer" {
  run bash -c 'source "$1/lib/common.sh"; source "$1/modules/sites/wordpress.sh"
    site_render_typecho_caddy tc.example.com /var/www/tc 0' _ "$ROOT"
  [ "$status" -eq 0 ]
  [[ "$output" != *"/install.php"* ]]
  [[ "$output" == *"/config.inc.php"* ]]
}

rollback_case() {
  run bash -c 'ROOT_DIR="$1"; T="$2"; MODE="$3"
    source "$ROOT_DIR/lib/common.sh"; source "$ROOT_DIR/lib/state.sh"
    source "$ROOT_DIR/lib/firewall.sh"; source "$ROOT_DIR/lib/caddy.sh"
    source "$ROOT_DIR/lib/db.sh"; source "$ROOT_DIR/lib/registry.sh"; source "$ROOT_DIR/lib/secrets.sh"
    SITE_WWW_ROOT="$T/www"; CADDY_CONF_DIR="$T/caddy"; mkdir -p "$SITE_WWW_ROOT"
    source "$ROOT_DIR/modules/sites/wordpress.sh"
    site_is_root() { true; }
    site_dns_preflight() { :; }; site_ensure_runtime() { :; }; site_install_wp_cli() { :; }
    install() { mkdir -p "${!#}"; }; chown() { :; }
    db_create() { :; }; db_drop() { echo "DROPPED $1"; }
    site_prepare_wordpress_files() {
      case "$MODE" in return) return 1 ;; die) die boom ;; errexit) false ;; esac
    }
    OKKK_YES=1
    site_add blog blog.example.com t a@example.com zh_CN 0 1' _ "$ROOT" "$BATS_TEST_TMPDIR" "$1"
  [ "$status" -ne 0 ]
  [[ "$output" == *"DROPPED wp_blog"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/www/blog" ]
}

@test "site add rolls back after return 1" { rollback_case return; }
@test "site add rolls back after die" { rollback_case die; }
@test "site add rolls back after set -e failure" { rollback_case errexit; }

@test "caddy_add removes the fragment when validate fails" {
  export CADDY_MAIN_FILE="$BATS_TEST_TMPDIR/Caddyfile" CADDY_CONF_DIR="$BATS_TEST_TMPDIR/caddy"
  printf 'import %s/*.caddy\n' "$CADDY_CONF_DIR" >"$CADDY_MAIN_FILE"
  run bash -c 'source "$1/lib/common.sh"; source "$1/lib/caddy.sh"; OKKK_DRY_RUN=0
    caddy() { return 1; }; systemctl() { return 0; }
    caddy_add site-bad "bad.example.com { nonsense }"' _ "$ROOT"
  [ "$status" -ne 0 ]
  [ ! -e "$CADDY_CONF_DIR/site-bad.caddy" ]
}

@test "backup_docker_projects succeeds when no okkk projects exist" {
  printf '#!/bin/sh\nexit 0\n' >"$BATS_TEST_TMPDIR/bin/docker"
  chmod +x "$BATS_TEST_TMPDIR/bin/docker"
  run env PATH="$BATS_TEST_TMPDIR/bin:$PATH" bash -c \
    'source "$1/lib/common.sh"; source "$1/modules/tools/backup.sh"; backup_docker_projects; echo "rc=$?"' _ "$ROOT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"rc=0"* ]]
}

@test "unknown global option is rejected" {
  run bash "$ROOT/okk" --bogus-option version
  [ "$status" -eq 2 ]
}

@test "site_add has no stray auth_key command" {
  ! grep -Eq '^[[:space:]]*auth_key[[:space:]]+logged_in_key' "$BATS_TEST_DIRNAME/../modules/sites/wordpress.sh"
}

@test "ssh hardening drop-in sorts before cloud-init" {
  grep -q '00-okkk-hardening.conf' "$BATS_TEST_DIRNAME/../modules/tools/ssh-hardening.sh"
}
