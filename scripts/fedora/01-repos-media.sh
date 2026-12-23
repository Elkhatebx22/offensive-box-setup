#!/usr/bin/env bash
# =============================================================================
#  01-repos-media.sh (GNOME edition)
#  RPM Fusion (free/nonfree/tainted) + OpenH264 + media stack
#  Package list: manifests/fedora-user-apps.ini manifest block [media]
# =============================================================================
set -euo pipefail

DRY_RUN=0
WITH_SPOTIFY=0
WITH_SPICETIFY=0

usage() {
    cat <<EOF
Usage: sudo $0 [--spotify] [--spicetify] [--dry-run]
  --spotify    Also install Spotify (system Flatpak from Flathub).
  --spicetify  Install Spotify (if needed) + Spicetify CLI/Marketplace and
               apply it for the invoking user (opt-in; implies Spotify).
  --dry-run    Show what would be done without changing the system.
EOF
}

while (($#)); do
    case $1 in
        --spotify)   WITH_SPOTIFY=1 ;;
        --spicetify) WITH_SPICETIFY=1 ;;
        --dry-run)   DRY_RUN=1 ;;
        -h|--help)   usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
    shift
done

# shellcheck source=../../lib/fedora/common.sh
source "$(dirname "$(readlink -f "$0")")/../../lib/fedora/common.sh"

main() {
    stage_init "GNOME Stage 01 — RPM Fusion + OpenH264 + media"
    require_network

    step "DNF plugins + base tools"
    install_pkgs dnf5-plugins dnf-plugins-core curl

    step "Enabling RPM Fusion (free + nonfree + tainted) + OpenH264"
    if ! pkg_installed rpmfusion-free-release || ! pkg_installed rpmfusion-nonfree-release; then
        local fver
        fver=$(rpm -E %fedora)
        run dnf install -y \
            "https://download1.rpmfusion.org/free/fedora/rpmfusion-free-release-${fver}.noarch.rpm" \
            "https://download1.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-${fver}.noarch.rpm"
    else
        info "RPM Fusion release packages already installed."
    fi

    install_pkgs rpmfusion-free-release-tainted rpmfusion-nonfree-release-tainted \
        rpmfusion-free-appstream-data rpmfusion-nonfree-appstream-data
    run dnf -y config-manager setopt rpmfusion-free-tainted.enabled=1
    run dnf -y config-manager setopt rpmfusion-nonfree-tainted.enabled=1
    run dnf -y config-manager setopt fedora-cisco-openh264.enabled=1
    ok "RPM Fusion free/nonfree/tainted + OpenH264 enabled."

    step "Installing drivers/helpers media stack (curated — no NVIDIA/AMD VA drivers)"
    install_pkg_section "$DRIVERS_HELPERS_FILE" media --allowerasing

    if (( WITH_SPOTIFY )); then
        step "Optional: Spotify (system Flatpak)"
        ensure_flatpak_app com.spotify.Client
    fi

    if (( WITH_SPICETIFY )); then
        step "Optional: Spicetify (Spotify CLI + Marketplace for invoking user)"
        local -a sp_args=()
        if (( DRY_RUN )); then sp_args+=(--dry-run); fi
        bash "$SCRIPTS_DIR/07-spicetify.sh" "${sp_args[@]}"
    fi

    stage_done "Stage 01 complete"
}

main "$@"
