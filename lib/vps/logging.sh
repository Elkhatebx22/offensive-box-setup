#!/usr/bin/env bash
# =============================================================================
#  lib/vps/logging.sh — VPS installer logging, warnings, fatal errors, and
#  stage log directory lifecycle (sourced by lib/vps/common.sh).
# =============================================================================
# shellcheck shell=bash

# shellcheck disable=SC2034  # read by lib/vps/tools.sh and finish_stage
INSTALLED=0
# shellcheck disable=SC2034  # read by lib/vps/tools.sh and finish_stage
SKIPPED=0
WARNED=0

log() {
  printf '[%s] %s\n' "${STAGE_NAME:-vps-hunting}" "$*"
}

warn() {
  printf '[%s] warning: %s\n' "${STAGE_NAME:-vps-hunting}" "$*" >&2
  WARNED=$((WARNED + 1))
}

die() {
  printf '[%s] error: %s\n' "${STAGE_NAME:-vps-hunting}" "$*" >&2
  exit 1
}

on_error() {
  local code="$1" line="$2"
  printf '[%s] error: command failed (exit %s) at line %s; see %s\n' \
    "${STAGE_NAME:-?}" "$code" "$line" "${LOG_FILE:-?}" >&2
}

log_base_dir() {
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    printf '%s' "/var/log/vps-hunting"
  else
    [[ -n "${HOME:-}" && "$HOME" == /* ]] || die "HOME must be an absolute path"
    printf '%s' "$HOME/.local/state/vps-hunting/logs"
  fi
}

ensure_log_dir() {
  local stage="$1" base dir
  base="$(log_base_dir)"
  validate_install_path "log base" "$base"
  [[ "$stage" =~ ^[a-z0-9-]+$ ]] || die "invalid stage name for logs: $stage"
  dir="$base/$stage"
  if [[ -L "$base" || -L "$dir" ]]; then
    die "refusing symlinked log directory: $dir"
  fi
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    local path
    for path in "$base" "$dir"; do
      if [[ -e "$path" || -L "$path" ]]; then
        [[ -d "$path" && ! -L "$path" ]] || die "refusing invalid log directory: $path"
        [[ "$(stat -c '%u:%g' "$path")" == "0:0" ]] || die "log directory must be root-owned: $path"
      fi
    done
    install -d -m 0750 -o root -g root "$base" "$dir"
    chown root:root "$base" "$dir"
    chmod 0750 "$base" "$dir"
  else
    mkdir -p "$dir"
    [[ -d "$base" && ! -L "$base" && -d "$dir" && ! -L "$dir" ]] || die "refusing invalid log directory: $dir"
    [[ -O "$base" && -O "$dir" ]] || die "log directory is not owned by the current user: $dir"
    chmod 0700 "$base" "$dir" 2>/dev/null || true
  fi
  [[ -d "$dir" && ! -L "$dir" && -w "$dir" ]] || die "log directory not writable: $dir"
  printf '%s' "$dir"
}

init_logging() {
  STAGE_NAME="${1:?stage name required}"
  RUN_ID="${RUN_ID:-$(date +%Y%m%d-%H%M%S)}"
  [[ "$RUN_ID" =~ ^[0-9]{8}-[0-9]{6}$ ]] || die "invalid RUN_ID: $RUN_ID"
  export STAGE_NAME RUN_ID
  LOG_DIR="$(ensure_log_dir "$STAGE_NAME")"
  LOG_FILE="$LOG_DIR/$RUN_ID.log"
  [[ -L "$LOG_FILE" ]] && die "refusing symlinked log file: $LOG_FILE"
  if [[ -e "$LOG_FILE" && ! -f "$LOG_FILE" ]]; then
    die "refusing non-regular log file: $LOG_FILE"
  fi
  if [[ "$VPS_HUNT_LOG_REDIRECT" == "1" ]]; then
    exec > >(umask 077; exec tee -a -- "$LOG_FILE") 2>&1
  fi
  trap 'on_error $? $LINENO' ERR
  log "stage: $STAGE_NAME ($RUN_ID)"
}
