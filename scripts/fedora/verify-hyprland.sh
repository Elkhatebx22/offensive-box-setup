#!/usr/bin/env bash
# =============================================================================
#  verify-hyprland.sh  (Hyprland/DMS stage)
#  Verification for Hyprland/DMS (standalone or beside GNOME).
#  GNOME base checks live in 99-verify.sh.
#
#  Usage: sudo ./scripts/fedora/verify-hyprland.sh [--dry-run]
# =============================================================================
set -euo pipefail

# shellcheck disable=SC2034  # read by sourced lib helpers
EDITION="hyprland"
# shellcheck disable=SC2034  # read by sourced lib helpers
SCRIPT_NAME="verify-hyprland"
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck disable=SC2034  # read by sourced lib helpers
DRY_RUN=0

usage() {
    cat <<EOF
Usage: sudo ./scripts/fedora/${0##*/} [--dry-run]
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
source "$SCRIPT_DIR/../../lib/fedora/common.sh"

user_default_fm_is_dfiles() {
    local default
    default=$(run_as_user_capture xdg-mime query default inode/directory)
    [[ $default == "dev.duxlabs.files.desktop" ]]
}

hypr_wallpaper_configured() {
    local home=$1
    local session_file="$home/.local/state/dms/session.json"
    [[ -f $session_file ]] || return 1
    python3 - "$session_file" <<'PY'
import json
import os
import sys


def valid_path(value):
    return (
        isinstance(value, str)
        and os.path.isabs(value)
        and os.path.isfile(value)
    )


try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        data = json.load(fh)
except Exception:
    sys.exit(1)
if not isinstance(data, dict) or not valid_path(data.get("wallpaperPath")):
    sys.exit(1)
if data.get("perMonitorWallpaper"):
    sys.exit(1)
if data.get("perModeWallpaper") and not (
    valid_path(data.get("wallpaperPathLight"))
    and valid_path(data.get("wallpaperPathDark"))
):
    sys.exit(1)
sys.exit(0)
PY
}

main() {
    # shellcheck disable=SC2034  # read by init_logging in lib/fedora/common.sh
    NO_SETUP_LOCK=1
    verify_init
    stage_init "Hyprland/DMS verification"
    detect_target_user
    local target_home="$TARGET_HOME"

    step "System / shared base (GNOME optional)"
    check "Fedora 45"                    bash -c 'grep -qE "^VERSION_ID=\"?45\"?$" /etc/os-release'
    soft_check "GNOME Shell installed (optional)" rpm -q gnome-shell
    soft_check "RPM Fusion nonfree enabled (shared media stage)" \
        repo_enabled rpmfusion-nonfree
    info "  GPU: $(gpu_summary)"

    step "COPR repositories"
    check "COPR lionheartp/Hyprland"        copr_enabled lionheartp/Hyprland
    check "COPR duxlabs/dms-git"            copr_enabled duxlabs/dms-git
    check "COPR duxlabs/dux-repo"           copr_enabled duxlabs/dux-repo

    step "Hyprland / DMS desktop stack"
    check "hyprland installed"              rpm -q hyprland
    check "hyprland-uwsm session"           test -f /usr/share/wayland-sessions/hyprland-uwsm.desktop
    check "dms installed"                   rpm -q dms
    check "quickshell-git installed"        rpm -q quickshell-git
    check "dux-greeter installed"           rpm -q dux-greeter
    check "kitty installed"                 rpm -q kitty
    soft_check "dux-files installed"        rpm -q dux-files
    soft_check "dfiles binary present"      test -x /usr/bin/dfiles
    soft_check "uwsm installed"             rpm -q uwsm
    soft_check "xdg-desktop-portal-hyprland installed" rpm -q xdg-desktop-portal-hyprland

    step "Login managers"
    local dm_link
    dm_link=$(readlink -f /etc/systemd/system/display-manager.service 2>/dev/null || true)
    info "  display-manager.service -> ${dm_link:-none}"
    check "greetd installed"                rpm -q greetd
    check "sddm installed (fallback)"       rpm -q sddm
    soft_check "greetd config uses dms-greeter" bash -c 'grep -q dms-greeter /etc/greetd/config.toml 2>/dev/null'
    soft_check "SDDM Wayland config"        test -f /etc/sddm.conf.d/10-wayland.conf
    if [[ $dm_link == */greetd.service ]]; then
        check "greetd active (current display manager)" systemctl is-active greetd
    elif [[ $dm_link == */sddm.service ]]; then
        check "sddm active (current display manager)" systemctl is-active sddm
    else
        soft_check "display-manager.service linked" test -L /etc/systemd/system/display-manager.service
    fi

    step "User services (dms / dfiles / dsearch / oo7 / hypridle)"
    check "dms.service enabled via hyprland-session.target" \
        test -L "$target_home/.config/systemd/user/hyprland-session.target.wants/dms.service"
    check "dms.service not enabled via graphical-session.target (GNOME-safe)" \
        test ! -e "$target_home/.config/systemd/user/graphical-session.target.wants/dms.service"
    check "dfiles.service enabled via hyprland-session.target" \
        test -L "$target_home/.config/systemd/user/hyprland-session.target.wants/dfiles.service"
    check "hypridle.service enabled via hyprland-session.target" \
        test -L "$target_home/.config/systemd/user/hyprland-session.target.wants/hypridle.service"
    check "XDG autostart target enabled via hyprland-session.target" \
        test -L "$target_home/.config/systemd/user/hyprland-session.target.wants/xdg-desktop-autostart.target"
    check "UWSM bridge: wayland-wm@hyprland.desktop.service wants hyprland-session.target" \
        bash -c "grep -qs '^Wants=hyprland-session.target' '$target_home/.config/systemd/user/wayland-wm@hyprland.desktop.service.d/10-hyprland-session.conf'"
    check "dsearch.service enabled via default.target" \
        test -L "$target_home/.config/systemd/user/default.target.wants/dsearch.service"
    check "oo7-daemon.service enabled via default.target (Secret Service)" \
        test -L "$target_home/.config/systemd/user/default.target.wants/oo7-daemon.service"
    soft_check "oo7-daemon user drop-in installs 64M memlock + single malloc arena" \
        bash -c "grep -qs '^LimitMEMLOCK=64M$' '$target_home/.config/systemd/user/oo7-daemon.service.d/10-memlock.conf' && grep -qs '^Environment=MALLOC_ARENA_MAX=1$' '$target_home/.config/systemd/user/oo7-daemon.service.d/10-memlock.conf'"
    soft_check "user@.service memlock drop-in installed (oo7)" \
        bash -c "grep -qs '^LimitMEMLOCK=64M$' /etc/systemd/system/user@.service.d/10-memlock.conf"
    soft_check "mako not installed (DMS owns notifications)" \
        bash -c '! rpm -q mako >/dev/null 2>&1'

    step "Dotfiles / wallpaper (optional)"
    soft_check "Hyprland wallpaper asset installed (background.jpg)" \
        test -f "$target_home/.config/hypr/background.jpg"
    soft_check "Hyprland dotfiles use Dux Files (vars.lua)" \
        grep -qs '^fileManager[[:space:]]*=[[:space:]]*"dfiles"' "$target_home/.config/hypr/vars.lua"
    soft_check "hypridle config installed" \
        test -f "$target_home/.config/hypr/hypridle.conf"
    soft_check "hypridle locks via DMS" \
        grep -qs 'dms ipc call lock lock' "$target_home/.config/hypr/hypridle.conf"
    soft_check "autostart leaves MPRIS to DMS (no playerctld proxy)" \
        bash -c "[[ -f '$target_home/.config/hypr/autostart.lua' ]] && ! grep -qE '^[[:space:]]*hl\\.exec_cmd\\([^)]*playerctld' '$target_home/.config/hypr/autostart.lua'"
    soft_check "legacy playerctld MPRIS proxy not running" \
        bash -c "! pgrep -u '$TARGET_UID' -x playerctld >/dev/null 2>&1"
    soft_check "Dux Files is default directory handler" \
        user_default_fm_is_dfiles
    soft_check "Dux Files portal file chooser configured for Hyprland" \
        grep -qs '^org\.freedesktop\.impl\.portal\.FileChooser=dfiles;' \
            "$target_home/.config/xdg-desktop-portal/hyprland-portals.conf"
    soft_check "DMS Hyprland wallpaper configured" \
        hypr_wallpaper_configured "$target_home"

    step "User groups (add-on)"
    check "user ${TARGET_USER} in input"    user_in_group "$TARGET_USER" input
    check "user ${TARGET_USER} in greeter"  user_in_group "$TARGET_USER" greeter
    soft_check "user ${TARGET_USER} in libvirt (optional GNOME base)" \
        user_in_group "$TARGET_USER" libvirt

    step "GPU driver (optional)"
    if nvidia_module_loaded; then
        if nvidia_smi_works; then
            ok "NVIDIA proprietary driver loaded and nvidia-smi works"
            PASS=$((PASS + 1))
        else
            err "nvidia module loaded but nvidia-smi failed"
            FAIL=$((FAIL + 1))
        fi
    else
        info "  Proprietary nvidia module not loaded (normal for nouveau/NVK or non-NVIDIA GPUs)."
    fi

    echo
    banner "RESULT: PASS=${PASS}  FAIL=${FAIL}  WARN=${WARN_N}"
    info "Log: $CURRENT_LOG"
    info "Optional GNOME checks: sudo $SCRIPTS_DIR/99-verify.sh"
    if (( FAIL == 0 )); then
        ok "Hyprland/DMS checks out. GNOME (if installed) remains available at the login screen."
    else
        err "${FAIL} check(s) failed — see the lines marked ✗ above."
        exit 1
    fi
}

main "$@"
