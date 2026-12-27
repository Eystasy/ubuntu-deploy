#!/usr/bin/env bash
# shellcheck disable=SC2034,SC1091
set -Eeuo pipefail
# shellcheck disable=SC2034
MOD_ID=linkding
MOD_NAME='linkding'
MOD_CATEGORY=apps
MOD_DEPS=(docker caddy)
MOD_MEM_MB=130
MOD_PORTS='none'
MOD_MULTI=0
APP_ID=linkding
APP_NAME='linkding'
APP_DOMAIN_VAR=LINKDING_DOMAIN
APP_PORT=9090
APP_CONTAINER_PORT=9090
source "${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}/lib/docker-app.sh"
mod_install() { app_install '' link 'linkding.yaml' 9090 256m; }
mod_status() { app_status; }
mod_uninstall() { app_uninstall; }
