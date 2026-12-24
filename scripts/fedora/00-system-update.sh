#!/usr/bin/env bash
# =============================================================================
#  00-system-update.sh (shared Fedora stage)
#  Refreshes DNF metadata and upgrades installed system packages, or refreshes
#  metadata only with --refresh-only for the smart preflight update option.
# =============================================================================
set -euo pipefail

DRY_RUN=0
REFRESH_ONLY=0

usage() {
    cat <<EOF
Usage: sudo $0 [--refresh-only] [--dry-run]
  Default         Refresh metadata and upgrade installed packages
                  (dnf upgrade --refresh, run as dnf -y upgrade --refresh).
  --refresh-only  Refresh repository metadata only (dnf makecache --refresh);
                  do not upgrade installed packages.
  --dry-run       Show the dnf command without changing the system.
  -h, --help      Show this help.
EOF
}

while (($#)); do
    case $1 in
        --refresh-only) REFRESH_ONLY=1 ;;
        --dry-run) DRY_RUN=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
    shift
done

# shellcheck source=../../lib/fedora/common.sh
source "$(dirname "$(readlink -f "$0")")/../../lib/fedora/common.sh"

main() {
    stage_init "Fedora Stage 00 — System update / repository refresh"
    require_network

    if [[ $REFRESH_ONLY == 1 ]]; then
        step "Refresh repository metadata only (no package upgrades)"
        run dnf makecache --refresh

        if [[ $DRY_RUN != 1 ]]; then
            ok "Repository metadata refreshed."
        fi
    else
        step "Refresh package metadata and upgrade installed packages"
        run dnf -y upgrade --refresh

        if [[ $DRY_RUN != 1 ]]; then
            ok "System packages are up to date."
        fi
    fi
    stage_done "Stage 00 complete"
}

main "$@"
