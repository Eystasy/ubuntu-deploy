#!/usr/bin/env bash
# shellcheck disable=SC2034,SC1091
set -Eeuo pipefail
# shellcheck disable=SC2034
MOD_ID=memos
MOD_NAME='Memos'
MOD_CATEGORY=apps
MOD_DEPS=(docker caddy)
MOD_MEM_MB=60
MOD_PORTS='none'
MOD_MULTI=0
APP_ID=memos
APP_NAME='Memos'
APP_DOMAIN_VAR=MEMOS_DOMAIN
APP_PORT=5230
APP_CONTAINER_PORT=5230
source "${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}/lib/docker-app.sh"
mod_install() { app_install '' memo 'memos.yaml' 5230 192m; }
mod_status() { app_status; }
mod_uninstall() { app_uninstall; }
