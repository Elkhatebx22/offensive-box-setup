#!/usr/bin/env bash
# =============================================================================
#  switch-login.sh  (Hyprland edition)
#  Switch the default display manager between greetd (+ DMS greeter), SDDM
#  Wayland, and GDM (the GNOME workstation default).
#
#  Usage:
#    sudo ./scripts/fedora/switch-login.sh                      (show current display manager)
#    sudo ./scripts/fedora/switch-login.sh greetd               (DMS greeter)
#    sudo ./scripts/fedora/switch-login.sh sddm                 (SDDM Wayland)
#    sudo ./scripts/fedora/switch-login.sh gdm                  (restore GNOME login)
#    sudo ./scripts/fedora/switch-login.sh --dry-run greetd     (preview only)
# =============================================================================
set -euo pipefail

# shellcheck disable=SC2034  # read by sourced lib helpers
EDITION="hyprland"
# shellcheck disable=SC2034  # read by sourced lib helpers
SCRIPT_NAME="switch-login"
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck disable=SC2034  # read by sourced lib helpers
DRY_RUN=0
TARGET_DM=""

usage() {
    cat <<EOF
Usage: sudo ./scripts/fedora/${0##*/} [--dry-run] [gdm|greetd|sddm]

Shows the current display manager when no target is given, or switches to:
  greetd   greetd + DMS greeter (writes DMS greetd config if missing)
  sddm     SDDM Wayland (writes SDDM Wayland config if missing)
  gdm      GNOME Display Manager (restores the GNOME base login manager)

Options:
  --dry-run   Show what would be done without changing the system.
  -h, --help  Show this help.

Install the login-manager packages first with scripts/fedora/hyprland-dms.sh.
EOF
}

# shellcheck disable=SC2034  # DRY_RUN is read by sourced lib helpers
while [[ $# -gt 0 ]]; do
    case $1 in
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        gdm|greetd|sddm)
            if [[ -n $TARGET_DM ]]; then
                echo "Only one display manager may be specified." >&2
                usage >&2
                exit 1
            fi
            TARGET_DM=$1
            shift
            ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

# shellcheck source=../../lib/fedora/common.sh
source "$SCRIPT_DIR/../../lib/fedora/common.sh"

if [[ -z $TARGET_DM ]]; then
    stage_init
    info "Current display manager: $(current_display_manager)"
    echo "Usage: sudo $0 [--dry-run] {gdm|greetd|sddm}"
    info "Log: $CURRENT_LOG"
    exit 0
fi

stage_init
require_cmds systemctl

case $TARGET_DM in
    greetd)
        pkg_installed greetd || die "greetd is not installed. Run scripts/fedora/hyprland-dms.sh first."
        [[ -x /usr/bin/dms-greeter ]] || warn "dms-greeter not found — greeter may fall back to agreety."
        ;;
    sddm)
        pkg_installed sddm || die "sddm is not installed. Run scripts/fedora/hyprland-dms.sh first."
        ;;
    gdm)
        pkg_installed gdm || die "gdm is not installed."
        ;;
esac
display_manager_unit "$TARGET_DM" >/dev/null \
    || die "Unit file for ${TARGET_DM} not found."

# Ensure the selected login manager has the Wayland/DMS config it needs,
# especially when the add-on was initially installed with --no-greeter.
case $TARGET_DM in
    greetd)
        ensure_greetd_dms_config
        ;;
    sddm)
        ensure_sddm_wayland_config
        ;;
    gdm)
        ;;
esac

info "Switching display manager to: ${TARGET_DM}"
set_display_manager "$TARGET_DM"

ok "Display manager is now: ${TARGET_DM}"
info "Reboot to apply, or from a TTY run:  sudo systemctl restart display-manager"
info "(Restarting the display manager from inside a graphical session will kill it.)"
info "Log: $CURRENT_LOG"
