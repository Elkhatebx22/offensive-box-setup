#!/usr/bin/env bash
# 00-update.sh — refresh apt metadata and upgrade installed packages.
set -Eeuo pipefail

_src="${BASH_SOURCE[0]}"
if [[ "$_src" == */* ]]; then _dir="${_src%/*}"; else _dir="."; fi
SCRIPT_DIR="$(cd "$_dir/../.." && pwd)"
# shellcheck source=../../lib/vps/common.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/vps/common.sh"

need_root
init_logging "update"
detect_os

install_apt_updates() {
  log "Refreshing apt metadata and upgrading installed packages"
  run_cmd apt-get update
  run_cmd apt-get -y upgrade \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold
}

install_apt_updates
finish_stage
