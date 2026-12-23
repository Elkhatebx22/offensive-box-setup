#!/usr/bin/env bash
# =============================================================================
#  00-system-update.sh (GNOME edition)
#  Refreshes DNF metadata and upgrades installed system packages.
# =============================================================================
set -euo pipefail

DRY_RUN=0

usage() {
    cat <<EOF
Usage: sudo $0 [--dry-run]
  --dry-run   Show the dnf upgrade command without changing the system.
  -h, --help  Show this help.
EOF
}

while (($#)); do
    case $1 in
        --dry-run) DRY_RUN=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
    shift
done

# shellcheck source=../../lib/fedora/common.sh
source "$(dirname "$(readlink -f "$0")")/../../lib/fedora/common.sh"

main() {
    stage_init "GNOME Stage 00 — System update / upgrade"
    require_network

    step "Refresh package metadata and upgrade installed packages"
    run dnf -y upgrade --refresh

    if [[ $DRY_RUN != 1 ]]; then
        ok "System packages are up to date."
    fi
    stage_done "Stage 00 complete"
}

main "$@"
