#!/usr/bin/env bash
# 30-fuzz.sh — content discovery, fuzzing and XSS/403 tools.
set -Eeuo pipefail

_src="${BASH_SOURCE[0]}"
if [[ "$_src" == */* ]]; then _dir="${_src%/*}"; else _dir="."; fi
SCRIPT_DIR="$(cd "$_dir/../.." && pwd)"
# shellcheck source=../../lib/vps/common.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/vps/common.sh"

need_root
init_logging "fuzz"

process_tool_stage "fuzz"
finish_stage
