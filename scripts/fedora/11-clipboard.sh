#!/usr/bin/env bash
# =============================================================================
#  11-clipboard.sh (GNOME edition)
#  Installs a Windows-style clipboard history for the GNOME desktop:
#    - GPaste daemon + GNOME Shell extension (manifests/fedora-user-apps.ini [clipboard])
#    - enables the GPaste extension for the invoking desktop user
#    - maps Super+V to open clipboard history, and moves GNOME's notification
#      tray shortcut from Super+V to Super+M so the two do not conflict
#
#  Usage: sudo ./scripts/fedora/11-clipboard.sh [--dry-run]
# =============================================================================
set -euo pipefail

# shellcheck disable=SC2034  # read by sourced lib helpers
DRY_RUN=0
GPASTE_UUID="GPaste@gnome-shell-extensions.gnome.org"

usage() {
    cat <<EOF
Usage: sudo $0 [--dry-run]
  --dry-run   Show what would be done without changing the system.
  -h, --help  Show this help.

Installs and configures GPaste clipboard history for the invoking user
(SUDO_USER):
  - installs gpaste + gnome-shell-extension-gpaste
  - enables ${GPASTE_UUID}
  - binds Super+V to GPaste clipboard history
  - moves GNOME notifications from Super+V to Super+M

Afterwards, log out and back in, then press Super+V to view clipboard history.
EOF
}

# shellcheck disable=SC2034  # DRY_RUN is read by sourced lib helpers
for a in "$@"; do
    case $a in
        --dry-run) DRY_RUN=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $a" >&2; usage >&2; exit 1 ;;
    esac
done

# shellcheck source=../../lib/fedora/common.sh
source "$(dirname "$(readlink -f "$0")")/../../lib/fedora/common.sh"

# shellcheck disable=SC2034  # read by lib/fedora/user.sh when building commands
USER_RUN_DBUS=1

main() {
    stage_init "GNOME Stage 11 — Clipboard history (GPaste, Super+V)"
    detect_target_user
    ok "Target user: ${TARGET_USER} (${TARGET_HOME})"

    step "GPaste clipboard manager packages"
    install_pkg_section "$SYS_APPS_FILE" clipboard --no-weak-deps

    step "Enable GPaste GNOME Shell extension"
    gnome_enable_extension "$GPASTE_UUID"

    step "Windows-style clipboard history shortcut"
    # GNOME uses Super+V for the notification tray by default; move it to
    # Super+M so GPaste can use Super+V like Windows Win+V.
    gnome_apply_settings \
        org.gnome.shell.keybindings toggle-message-tray "['<Super>m']" \
        org.gnome.GPaste show-history "'<Super>v'"

    stage_done "Stage 11 complete"
    info "Log out and back in to load the GPaste extension."
    info "Press Super+V to open clipboard history (GNOME notifications: Super+M)."
    info "Mark sensitive entries as passwords with Ctrl+Alt+S inside GPaste."
    info "CLI: gpaste-client history | gpaste-client get 0"
    info "GNOME shortcuts guide: docs/gnome-shortcuts.md"
}

main "$@"
