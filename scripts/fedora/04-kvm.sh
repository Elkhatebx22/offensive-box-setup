#!/usr/bin/env bash
# =============================================================================
#  04-kvm.sh (GNOME edition)
#  KVM / libvirt / QEMU / virt-manager stack (manifests/fedora-user-apps.ini [kvm])
#  + libvirt group & service.
# =============================================================================
set -euo pipefail

DRY_RUN=0

usage() {
    cat <<EOF
Usage: sudo $0 [--dry-run]
  --dry-run   Show what would be done without changing the system.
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
    stage_init "GNOME Stage 04 — Virtualization (KVM / libvirt)"
    detect_target_user

    step "KVM packages"
    install_pkg_section "$SYS_APPS_FILE" kvm --no-weak-deps

    step "libvirt service and user group"
    # Fedora 45 uses modular libvirt daemons. The legacy monolithic
    # libvirtd.service conflicts with virtqemud.service, so enable the modular
    # socket and disable libvirtd if an older run enabled it.
    enable_service_now virtqemud.socket

    local unit
    for unit in libvirtd.service libvirtd.socket libvirtd-ro.socket libvirtd-admin.socket; do
        systemctl list-unit-files "$unit" 2>/dev/null | grep -q "^${unit}[[:space:]]" || continue
        if systemctl is-enabled --quiet "$unit" 2>/dev/null || systemctl is-active --quiet "$unit" 2>/dev/null; then
            if (( DRY_RUN )); then
                info "[dry-run] would disable --now $unit (legacy libvirtd conflicts with virtqemud)"
                _log_write "DRYRUN systemctl disable --now $unit"
            else
                run systemctl disable --now "$unit"
            fi
        fi
    done

    # libvirtd.service lists virtlogd/virtlockd sockets in Also=, so disabling
    # it drops their enablement symlinks even though modular virtqemud needs
    # them (Fedora presets enable them). Re-enable both explicitly.
    enable_service_now virtlogd.socket
    enable_service_now virtlockd.socket

    step "libvirt user group"
    ensure_user_in_group libvirt "is libvirt installed?" || true

    if [[ -e /dev/kvm ]]; then
        ok "/dev/kvm is available."
    else
        warn "/dev/kvm not found — check that VT-x and VT-d are enabled in BIOS/UEFI."
    fi

    stage_done "Stage 04 complete"
}

main "$@"
