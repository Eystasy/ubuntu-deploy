#!/usr/bin/env bash
# shellcheck disable=SC2034,SC1091
set -Eeuo pipefail
# shellcheck disable=SC2034
MOD_ID=nezha
MOD_NAME='哪吒探针'
MOD_CATEGORY=apps
MOD_DEPS=(docker caddy)
MOD_MEM_MB=60
MOD_PORTS='none'
MOD_MULTI=0
APP_ID=nezha
APP_NAME='哪吒探针'
APP_DOMAIN_VAR=NEZHA_DOMAIN
APP_PORT=8008
APP_CONTAINER_PORT=8008
# shellcheck source=lib/docker-app.sh
source "${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}/lib/docker-app.sh"
mod_install() { app_install '' up 'nezha.yaml' 8008 192m; }
mod_status() { app_status; }
mod_uninstall() { app_uninstall; }
