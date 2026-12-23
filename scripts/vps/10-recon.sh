#!/usr/bin/env bash
# 10-recon.sh — subdomain, DNS and ASN recon tools plus massdns.
set -Eeuo pipefail

_src="${BASH_SOURCE[0]}"
if [[ "$_src" == */* ]]; then _dir="${_src%/*}"; else _dir="."; fi
SCRIPT_DIR="$(cd "$_dir/../.." && pwd)"
# shellcheck source=../../lib/vps/common.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/vps/common.sh"

need_root
init_logging "recon"

install_massdns() {
  local name="massdns" key="gitmake|${MASSDNS_URL}@${MASSDNS_REF}"
  local src="$BUILD_DIR/src/massdns" artifact="$BIN_DIR/massdns"
  if (( ! FORCE )) && stamp_matches "$name" "$key" "$artifact" && [[ -x "$artifact" ]]; then
    log "[skip] massdns already installed (${MASSDNS_REF:0:12})"
    SKIPPED=$((SKIPPED + 1))
    return 0
  fi
  if (( DRY_RUN )); then
    log "[dry-run] build massdns ${MASSDNS_REF:0:12} -> $artifact"
    INSTALLED=$((INSTALLED + 1))
    return 0
  fi
  ensure_build_dirs
  fetch_pinned "$MASSDNS_URL" "$MASSDNS_REF" "$src"
  local build_src="$BUILD_DIR/src/build-massdns"
  [[ -L "$build_src" ]] && die "refusing symlinked massdns build directory: $build_src"
  rm -rf -- "$build_src"
  install -d -m 0755 -o root -g root "$build_src"
  register_temp_path "$build_src"
  cp -a "$src/." "$build_src/"
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    chown -R "$HUNTER_USER:$HUNTER_GROUP" "$build_src"
  fi
  run_as_hunter make -C "$build_src"
  [[ -d "$build_src/bin" && ! -L "$build_src/bin" ]] || die "massdns build did not produce a safe bin directory"
  [[ -f "$build_src/bin/massdns" && -x "$build_src/bin/massdns" && ! -L "$build_src/bin/massdns" ]] \
    || die "massdns build did not produce $build_src/bin/massdns"
  install_binary_atomic "$build_src/bin/massdns" "$artifact" 0755
  rm -rf -- "$build_src"
  write_stamp "$name" "$key" "$artifact"
  log "[ok] installed massdns (${MASSDNS_REF:0:12})"
  INSTALLED=$((INSTALLED + 1))
}

process_tool_stage "recon"
install_massdns
finish_stage
