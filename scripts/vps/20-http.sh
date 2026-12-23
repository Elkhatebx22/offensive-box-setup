#!/usr/bin/env bash
# 20-http.sh — HTTP probing, crawling, URL and JS extraction tools.
set -Eeuo pipefail

_src="${BASH_SOURCE[0]}"
if [[ "$_src" == */* ]]; then _dir="${_src%/*}"; else _dir="."; fi
SCRIPT_DIR="$(cd "$_dir/../.." && pwd)"
# shellcheck source=../../lib/vps/common.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/vps/common.sh"

need_root
init_logging "http"

process_tool_stage "http"
finish_stage
