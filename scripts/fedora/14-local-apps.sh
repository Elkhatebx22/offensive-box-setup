#!/usr/bin/env bash
# =============================================================================
#  14-local-apps.sh (GNOME edition, opt-in)
#  Pinned user-local / third-party apps from manifests/fedora-local-apps.ini:
#    - Antigravity IDE (system /opt, launcher, desktop, icon)
#    - Antigravity App + CLI (agy)
#    - GNOME GTK4 Theme Switcher
#    - T3 Code (AppImage, icons, CLI runtime, wrappers, service, drop-ins)
#    - OpenAI Codex CLI (standalone release tree)
#    - Pi coding agent (managed npm release tree)
#
#  Usage: sudo ./scripts/fedora/14-local-apps.sh [--dry-run]
# =============================================================================
set -euo pipefail

_LOCAL_APPS_SOURCE="${BASH_SOURCE[0]}"
ROOT_DIR="$(cd "$(dirname "$(readlink -f "$_LOCAL_APPS_SOURCE")")/../.." && pwd)"
# shellcheck source=../../lib/fedora/common.sh
source "$ROOT_DIR/lib/fedora/common.sh"
# shellcheck source=../../lib/fedora/local-apps-install.sh
source "$ROOT_DIR/lib/fedora/local-apps-install.sh"

main "$@"
