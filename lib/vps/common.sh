#!/usr/bin/env bash
# =============================================================================
#  lib/vps/common.sh — shared helper entrypoint for vps-hunting-server.
#  Sanitizes the environment, fixes runtime locations, and sources the
#  focused lib/vps/*.sh modules used by the VPS installer and verify stage.
# =============================================================================
# shellcheck shell=bash

set -Eeuo pipefail
umask 027

# Drop variables that can execute code, disable TLS checks or alter trust decisions.
unset BASH_ENV ENV CDPATH LD_PRELOAD LD_LIBRARY_PATH LD_AUDIT \
  PYTHONPATH PYTHONHOME PYTHONSTARTUP PYTHONUSERBASE PYTHONNOUSERSITE \
  GOFLAGS GONOSUMDB GONOSUMCHECK GOPRIVATE GONOPROXY GOINSECURE GOENV GOTOOLCHAIN GOWORK \
  GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_CONFIG GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_TEMPLATE_DIR GIT_CONFIG_GLOBAL \
  GIT_CONFIG_NOSYSTEM GIT_CONFIG_SYSTEM GIT_ALLOW_PROTOCOL GIT_LFS_SKIP_SMUDGE \
  GIT_SSL_NO_VERIFY GIT_SSL_CAINFO GIT_SSH GIT_SSH_COMMAND GIT_PROXY_COMMAND GIT_EXEC_PATH \
  CURL_HOME CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR REQUESTS_CA_BUNDLE PIP_CERT \
  PIP_EXTRA_INDEX_URL PIP_TRUSTED_HOST PIP_FIND_LINKS PIP_CONSTRAINT PIP_REQUIREMENT \
  PIP_CACHE_DIR PIP_NO_INDEX PIP_REQUIRE_VIRTUALENV PIP_CONFIG_FILE PIP_INDEX_URL \
  GEM_HOME GEM_PATH GEMRC RUBYOPT RUBYLIB BUNDLE_GEMFILE BUNDLE_PATH \
  APT_CONFIG

_common_src="${BASH_SOURCE[0]}"
if [[ "$_common_src" == */* ]]; then
  _common_dir="${_common_src%/*}"
else
  _common_dir="."
fi

# shellcheck source=logging.sh
source "$_common_dir/logging.sh"
# shellcheck source=fs.sh
source "$_common_dir/fs.sh"
# shellcheck source=runtime.sh
source "$_common_dir/runtime.sh"
# shellcheck source=manifest.sh
source "$_common_dir/manifest.sh"
# shellcheck source=stamps.sh
source "$_common_dir/stamps.sh"
# shellcheck source=downloads.sh
source "$_common_dir/downloads.sh"
# shellcheck source=tools.sh
source "$_common_dir/tools.sh"
# shellcheck source=snapshot.sh
source "$_common_dir/snapshot.sh"

# Fixed, root-trusted runtime locations. Environment overrides are intentionally ignored.
VPS_HUNT_ROOT="$(cd "$_common_dir/../.." && pwd)"
VPS_HUNT_PREFIX="/opt/vps-hunting"
STAMP_DIR="/var/lib/vps-hunting/stamps"
LOCK_STAGE_DIR="/var/lib/vps-hunting/locks"
BUILD_DIR="/var/lib/vps-hunting/build"
HUNTER_USER="hunter"
HUNTER_GROUP="hunter"
HUNTER_HOME="/home/$HUNTER_USER"
BIN_DIR="/usr/local/bin"
PIPX_HOME="/opt/pipx"
GEM_HOME_DIR="$VPS_HUNT_PREFIX/gems"
GEM_BIN_DIR="$VPS_HUNT_PREFIX/gem-bin"
GO_STAGE_BIN="$BUILD_DIR/go-bin"
HUNTER_GOPATH="$BUILD_DIR/go"
HUNTER_GOMODCACHE="$BUILD_DIR/go-mod"
HUNTER_GOCACHE="$BUILD_DIR/go-cache"
HUNTER_TMP="$BUILD_DIR/tmp"
LOCKS_DIR="$VPS_HUNT_ROOT/locks"
PY_LOCK_DIR="$LOCKS_DIR/python"
RB_LOCK_DIR="$LOCKS_DIR/ruby"
BUILD_LOCK="$PY_LOCK_DIR/build.txt"
PACKAGES_FILE="$VPS_HUNT_ROOT/manifests/vps-hunting-server.ini"
export PACKAGES_FILE

DRY_RUN="${DRY_RUN:-0}"
FORCE="${FORCE:-0}"
VPS_HUNT_LOG_REDIRECT="${VPS_HUNT_LOG_REDIRECT:-1}"
[[ "$DRY_RUN" =~ ^[01]$ ]] || die "invalid DRY_RUN value: $DRY_RUN"
[[ "$FORCE" =~ ^[01]$ ]] || die "invalid FORCE value: $FORCE"
[[ "$VPS_HUNT_LOG_REDIRECT" =~ ^[01]$ ]] || die "invalid VPS_HUNT_LOG_REDIRECT value: $VPS_HUNT_LOG_REDIRECT"

# Never inherit an untrusted PATH, including when running as root.
export PATH="$BIN_DIR:/usr/local/go/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin"
export DEBIAN_FRONTEND="noninteractive"
export LANG="C.UTF-8"
export LC_ALL="C.UTF-8"

# Root always uses the system temp directory; unprivileged verify may use its own TMPDIR.
if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
  [[ -d /tmp && ! -L /tmp ]] || die "/tmp is missing or is a symlink"
  TMPDIR="/tmp"
else
  tmp_candidate="${TMPDIR:-/tmp}"
  if [[ "$tmp_candidate" != /* || "$tmp_candidate" == *$'\n'* || ! -d "$tmp_candidate" ||
        -L "$tmp_candidate" || ! -w "$tmp_candidate" ]]; then
    tmp_candidate="/tmp"
  fi
  TMPDIR="$tmp_candidate"
fi
export TMPDIR

# Sanitized, deterministic tool configuration.
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
export GIT_TERMINAL_PROMPT=0
export GIT_ASKPASS=/bin/false
export GIT_ALLOW_PROTOCOL=https
export GIT_LFS_SKIP_SMUDGE=1
export GOTOOLCHAIN=local
export GOENV=off
export GOFLAGS=""
export GOPROXY="https://proxy.golang.org,direct"
export GOSUMDB="sum.golang.org"
export GONOSUMDB=""
export GONOSUMCHECK=""
export GOPRIVATE=""
export GONOPROXY=""
export GOINSECURE=""
export PYTHONNOUSERSITE=1
export PYTHONDONTWRITEBYTECODE=1
export PIP_CONFIG_FILE=/dev/null
export PIP_DISABLE_PIP_VERSION_CHECK=1
export PIP_NO_INPUT=1
export PIP_NO_CACHE_DIR=1
export PIP_INDEX_URL="https://pypi.org/simple"

trap cleanup_temps EXIT

validate_runtime_config
load_packages_vars
