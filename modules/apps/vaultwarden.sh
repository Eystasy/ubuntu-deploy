#!/usr/bin/env bash
# shellcheck disable=SC2034,SC1091
set -Eeuo pipefail
# shellcheck disable=SC2034
MOD_ID=vaultwarden
MOD_NAME='Vaultwarden'
MOD_CATEGORY=apps
MOD_DEPS=(docker caddy)
MOD_MEM_MB=80
MOD_PORTS='none'
MOD_MULTI=0
APP_ID=vaultwarden
APP_NAME='Vaultwarden'
APP_DOMAIN_VAR=VAULTWARDEN_DOMAIN
APP_PORT=8081
APP_CONTAINER_PORT=80
source "${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}/lib/docker-app.sh"
mod_install() { app_install '' vault 'vaultwarden.yaml' 8081 192m; }
mod_status() { app_status; }
mod_uninstall() { app_uninstall; }
