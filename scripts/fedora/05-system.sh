#!/usr/bin/env bash
# =============================================================================
#  05-system.sh (GNOME edition)
#  System/network/storage/monitoring utilities (manifests/fedora-user-apps.ini [system])
#  + baseline services.
# =============================================================================
set -euo pipefail

# shellcheck disable=SC2034  # read by sourced lib helpers
DRY_RUN=0

usage() {
    cat <<EOF
Usage: sudo $0 [--dry-run]
  --dry-run   Show what would be done without changing the system.
EOF
}

# shellcheck disable=SC2034  # DRY_RUN is read by sourced lib helpers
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
    stage_init "GNOME Stage 05 — System utilities + services"

    step "System utilities"
    install_pkg_section "$SYS_APPS_FILE" system --no-weak-deps

    step "Baseline services"
    local svc
    for svc in firewalld tuned tuned-ppd irqbalance mcelog smartd chronyd \
               fstrim.timer btrfs-scrub.timer; do
        enable_service_now "$svc"
    done

    if command -v tuned-adm &>/dev/null; then
        local cur rec
        cur=$(tuned-adm active 2>/dev/null | sed -n 's/^Current active profile: //p' | head -1 || true)
        rec=$(tuned-adm recommend 2>/dev/null | head -1 || true)
        info "tuned profile left unchanged (current: ${cur:-?}, recommended: ${rec:-?}; set with: tuned-adm profile balanced)"
    fi

    stage_done "Stage 05 complete"
}

main "$@"
