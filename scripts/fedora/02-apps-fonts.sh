#!/usr/bin/env bash
# =============================================================================
#  02-apps-fonts.sh (GNOME edition)
#  System apps + Arabic/UI/coding fonts (+ optional Flatpak user apps)
#  Packages: manifests/fedora-user-apps.ini [rpm]/[fonts]/[flatpak]
# =============================================================================
set -euo pipefail

DRY_RUN=0
WITH_FLATPAK=0

usage() {
    cat <<EOF
Usage: sudo $0 [--flatpak] [--dry-run]
  --flatpak   Also install optional system Flatpak apps from the [flatpak]
              section of manifests/fedora-user-apps.ini (Brave, Obsidian, Spotify,
              Notion, TickTick, Xmind, FDM, Termius, Outline client, Trayscale,
              OBS).
  --dry-run   Show what would be done without changing the system.
EOF
}

while (($#)); do
    case $1 in
        --flatpak) WITH_FLATPAK=1 ;;
        --dry-run) DRY_RUN=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
    shift
done

# shellcheck source=../../lib/fedora/common.sh
source "$(dirname "$(readlink -f "$0")")/../../lib/fedora/common.sh"

main() {
    stage_init "GNOME Stage 02 — Apps + fonts"

    step "Desktop apps"
    install_pkg_section "$SYS_APPS_FILE" rpm --no-weak-deps

    step "Fonts (Arabic + UI + coding)"
    install_pkg_section "$SYS_APPS_FILE" fonts --no-weak-deps
    if command -v fc-cache &>/dev/null && [[ $DRY_RUN != 1 ]]; then
        run fc-cache -f
    fi

    if (( WITH_FLATPAK )); then
        step "Optional Flatpak apps"
        require_pkg_file "$USER_APPS_FILE"
        local -a fp_apps=()
        mapfile -t fp_apps < <(read_pkg_section "$USER_APPS_FILE" flatpak)
        (( ${#fp_apps[@]} )) || die "No Flatpak apps found in [flatpak] of $USER_APPS_FILE"
        ensure_flatpak_apps "${fp_apps[@]}"
    fi

    stage_done "Stage 02 complete"
}

main "$@"
