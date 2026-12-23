#!/usr/bin/env bash
# =============================================================================
#  lib/vps/runtime.sh — runtime config validation, root/OS checks, and
#  sanitized execution as the unprivileged hunter user (sourced by common.sh).
# =============================================================================
# shellcheck shell=bash

validate_runtime_config() {
  validate_install_path VPS_HUNT_ROOT "$VPS_HUNT_ROOT"
  validate_install_path VPS_HUNT_PREFIX "$VPS_HUNT_PREFIX"
  validate_install_path STAMP_DIR "$STAMP_DIR"
  validate_install_path LOCK_STAGE_DIR "$LOCK_STAGE_DIR"
  validate_install_path BUILD_DIR "$BUILD_DIR"
  validate_install_path BIN_DIR "$BIN_DIR"
  validate_install_path PIPX_HOME "$PIPX_HOME"
  validate_install_path HUNTER_HOME "$HUNTER_HOME"
  validate_install_path PACKAGES_FILE "$PACKAGES_FILE"
  [[ "$HUNTER_USER" =~ ^[a-z_][a-z0-9_-]*$ ]] || die "unsafe runtime user name: $HUNTER_USER"
  [[ "$HUNTER_GROUP" =~ ^[a-z_][a-z0-9_-]*$ ]] || die "unsafe runtime group name: $HUNTER_GROUP"
  case "$HUNTER_HOME" in
    /root|/root/*) die "runtime home must not be under /root: $HUNTER_HOME" ;;
  esac
  case "$PACKAGES_FILE" in
    "$VPS_HUNT_ROOT/manifests/vps-hunting-server.ini") ;;
    *) die "unexpected manifest file path: $PACKAGES_FILE" ;;
  esac
}

run_cmd() {
  if (( DRY_RUN )); then
    log "[dry-run] $*"
    return 0
  fi
  log "+ $*"
  "$@"
}

need_root() {
  if (( DRY_RUN )); then
    return 0
  fi
  if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
    die "must run as root (use sudo)"
  fi
}

detect_os() {
  [[ -r /etc/os-release ]] || die "/etc/os-release not found"
  # shellcheck disable=SC1091
  . /etc/os-release
  case "${ID:-}" in
    debian|ubuntu)
      log "OS: ${PRETTY_NAME:-$ID}"
      ;;
    *)
      if (( DRY_RUN )); then
        warn "unsupported OS '${ID:-unknown}' (dry-run continues; real runs require Debian/Ubuntu)"
      else
        die "unsupported OS '${ID:-unknown}' (Debian/Ubuntu only)"
      fi
      ;;
  esac
  local arch
  arch="$(dpkg --print-architecture 2>/dev/null || uname -m)"
  case "$arch" in
    amd64|x86_64|arm64|aarch64) ;;
    *)
      if (( DRY_RUN )); then
        warn "unsupported architecture '$arch' (dry-run continues)"
      else
        die "unsupported architecture: $arch"
      fi
      ;;
  esac
}

run_as_hunter() {
  local env_args=(
    "HOME=$HUNTER_HOME"
    "USER=$HUNTER_USER"
    "LOGNAME=$HUNTER_USER"
    "SHELL=/bin/bash"
    "LANG=C.UTF-8"
    "LC_ALL=C.UTF-8"
    "TZ=UTC"
    "PATH=$BIN_DIR:/usr/local/go/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    "TMPDIR=$HUNTER_TMP"
    "GOTOOLCHAIN=local"
    "GOENV=off"
    "GOWORK=off"
    "GOFLAGS="
    "GOPROXY=https://proxy.golang.org,direct"
    "GOSUMDB=sum.golang.org"
    "GONOSUMDB="
    "GONOSUMCHECK="
    "GOPRIVATE="
    "GONOPROXY="
    "GOINSECURE="
    "GOPATH=$HUNTER_GOPATH"
    "GOMODCACHE=$HUNTER_GOMODCACHE"
    "GOCACHE=$HUNTER_GOCACHE"
    "GOBIN=$GO_STAGE_BIN"
    "GIT_CONFIG_NOSYSTEM=1"
    "GIT_CONFIG_GLOBAL=/dev/null"
    "GIT_CONFIG_SYSTEM=/dev/null"
    "GIT_TERMINAL_PROMPT=0"
    "GIT_ASKPASS=/bin/false"
    "GIT_ALLOW_PROTOCOL=https"
    "GIT_LFS_SKIP_SMUDGE=1"
    "PYTHONNOUSERSITE=1"
    "PYTHONDONTWRITEBYTECODE=1"
    "PIP_CONFIG_FILE=/dev/null"
    "PIP_DISABLE_PIP_VERSION_CHECK=1"
    "PIP_NO_INPUT=1"
    "PIP_NO_CACHE_DIR=1"
    "PIP_INDEX_URL=https://pypi.org/simple"
    "PIP_REQUIRE_VIRTUALENV=1"
    "PIPX_HOME=$PIPX_HOME"
    "PIPX_DEFAULT_PYTHON=/usr/bin/python3"
    "GEM_HOME=$GEM_HOME_DIR"
    "GEM_PATH=$GEM_HOME_DIR"
    "GEMRC=/dev/null"
  )
  log "+ [$HUNTER_USER] $*"
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    command -v runuser >/dev/null 2>&1 || die "runuser is required to build as $HUNTER_USER"
    (
      # Do not rely on root's possibly inaccessible working directory.
      cd "$HUNTER_HOME" 2>/dev/null || cd "$HUNTER_TMP" 2>/dev/null || cd /
      runuser -u "$HUNTER_USER" -- env -i "${env_args[@]}" "$@"
    )
  else
    env -i "${env_args[@]}" "$@"
  fi
}
