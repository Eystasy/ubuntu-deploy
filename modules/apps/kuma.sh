#!/usr/bin/env bash
# shellcheck disable=SC2034,SC1091
set -Eeuo pipefail
# shellcheck disable=SC2034
MOD_ID=kuma
MOD_NAME='Uptime Kuma'
MOD_CATEGORY=apps
MOD_DEPS=(docker caddy)
MOD_MEM_MB=180
MOD_PORTS='none'
MOD_MULTI=0
APP_ID=kuma
APP_NAME='Uptime Kuma'
APP_DOMAIN_VAR=KUMA_DOMAIN
APP_PORT=3001
APP_CONTAINER_PORT=3001
source "${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}/lib/docker-app.sh"
mod_install() { app_install '' kuma 'kuma.yaml' 3001 384m; }
mod_status() { app_status; }
mod_uninstall() { app_uninstall; }
