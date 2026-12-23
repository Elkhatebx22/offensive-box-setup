#!/usr/bin/env bash
# =============================================================================
#  lib/dashboard/config.sh — repository-relative paths and fixed runtime
#  locations used by dashboard.sh and its scan helpers (sourced).
# =============================================================================
# shellcheck shell=bash

ROOT_DIR="${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
USER_APPS="$ROOT_DIR/manifests/fedora-user-apps.ini"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
SECURITY_TOOLS="$ROOT_DIR/manifests/fedora-pentest.ini"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
VPS_MANIFEST="$ROOT_DIR/manifests/vps-hunting-server.ini"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
FEDORA_LOG_DIR="$ROOT_DIR/logs"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
CHECK_PARITY_SCRIPT="$ROOT_DIR/scripts/check-parity.sh"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
CHECK_UPDATES_SCRIPT="$ROOT_DIR/scripts/check-updates.sh"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
INSTALL_FEDORA_SCRIPT="$ROOT_DIR/scripts/install-fedora.sh"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
INSTALL_HYPRLAND_SCRIPT="$ROOT_DIR/scripts/install-hyprland.sh"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
INSTALL_VPS_SCRIPT="$ROOT_DIR/scripts/install-vps.sh"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
HARDEN_SSH_SCRIPT="$ROOT_DIR/scripts/harden-ssh.sh"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
FEDORA_VERIFY_SCRIPT="$ROOT_DIR/scripts/fedora/99-verify.sh"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
FEDORA_SYSTEM_UPDATE_SCRIPT="$ROOT_DIR/scripts/fedora/00-system-update.sh"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
HYPRLAND_VERIFY_SCRIPT="$ROOT_DIR/scripts/fedora/verify-hyprland.sh"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
PENTEST_SCRIPT="$ROOT_DIR/scripts/fedora/08-pentest.sh"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
PRUNE_LOGS_SCRIPT="$ROOT_DIR/scripts/maintenance/prune-logs.sh"
# shellcheck disable=SC2034  # snapshot path installed by scripts/install-vps.sh
VPS_VERIFY_SNAPSHOT="/var/lib/vps-hunting/installer/install-vps.sh"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
VPS_HUNTER_USER="hunter"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
VPS_HUNTER_HOME="/home/$VPS_HUNTER_USER"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
VPS_LOG_DIR="/var/log/vps-hunting"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
VPS_HUNTER_LOG_DIR="$VPS_HUNTER_HOME/.local/state/vps-hunting/logs"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
VPS_STAMP_DIR="/var/lib/vps-hunting/stamps"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
VPS_PREFIX="/opt/vps-hunting"
# shellcheck disable=SC2034  # read by sourced dashboard helpers/actions
VPS_LOCK_DIR="$ROOT_DIR/locks"
