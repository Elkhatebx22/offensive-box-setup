#!/usr/bin/env bash
# =============================================================================
#  hyprland-dms.sh  (Hyprland add-on)
#  Fedora 45 — COPRs + Hyprland/DMS desktop stack + greetd/SDDM login setup
#
#  Run this on top of the GNOME workstation base (scripts/install-fedora.sh).
#  It prepares Hyprland + DMS beside GNOME; base packages (repos/media, apps,
#  fonts, dev, KVM, system utilities, services) are owned by the GNOME edition
#  and are NOT repeated here.
#
#  Defaults:
#    * Enables COPRs: lionheartp/Hyprland, duxlabs/dms-git, duxlabs/dux-repo
#    * Installs Hyprland + DMS + greetd/dux-greeter + SDDM (fallback)
#    * Writes /etc/greetd/config.toml (DMS greeter) and SDDM Wayland config
#    * Sets greetd as the default display manager (use --sddm to pick SDDM,
#      --no-greeter to leave the current display manager untouched)
#
#  Usage: sudo ./scripts/fedora/hyprland-dms.sh [options]
# =============================================================================
set -euo pipefail

# shellcheck disable=SC2034  # read by sourced lib helpers
EDITION="hyprland"
# shellcheck disable=SC2034  # read by sourced lib helpers
SCRIPT_NAME="hyprland-dms"
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck disable=SC2034  # read by sourced lib helpers
DRY_RUN=0
DM_CHOICE="greetd"

usage() {
    cat <<EOF
Usage: sudo ./scripts/fedora/${0##*/} [options]

Options:
  --greetd               Use greetd + DMS greeter as default login manager (default).
  --sddm                 Use SDDM (Wayland) as default login manager instead.
  --no-greeter           Install packages but do not write login configs or switch
                         the display manager (keep GDM/current login manager).
  --dry-run              Show what would be done without changing the system.
  -h, --help             Show this help.

Prerequisite: run the GNOME workstation base first (from the repo root):
  sudo ./scripts/install-fedora.sh
EOF
}

# shellcheck disable=SC2034  # DRY_RUN is read by sourced lib helpers
for a in "$@"; do
    case $a in
        --greetd)      DM_CHOICE="greetd" ;;
        --sddm)        DM_CHOICE="sddm" ;;
        --no-greeter)  DM_CHOICE="none" ;;
        --dry-run)     DRY_RUN=1 ;;
        -h|--help)     usage; exit 0 ;;
        *) echo "Unknown option: $a" >&2; usage >&2; exit 1 ;;
    esac
done

# shellcheck source=../../lib/fedora/common.sh
source "$SCRIPT_DIR/../../lib/fedora/common.sh"

enable_repos() {
    step "DNF plugins"
    install_pkgs dnf5-plugins dnf-plugins-core

    step "Enabling Hyprland/DMS COPRs"
    local -a coprs=(lionheartp/Hyprland duxlabs/dms-git duxlabs/dux-repo)
    local copr
    for copr in "${coprs[@]}"; do
        if copr_enabled "$copr"; then
            info "COPR already enabled: ${copr}"
        else
            run dnf -y copr enable "$copr"
        fi
    done
}

main() {
    stage_init "Hyprland add-on (hyprland-dms) — COPRs + Hyprland/DMS + login setup"
    require_network
    detect_target_user

    # ------------------------------------------------------- GPU preflight
    step "Preflight: GPU / render node"
    local gpu_line
    gpu_line=$(gpu_summary)
    [[ -n $gpu_line ]] && info "GPU: ${gpu_line}"
    if nvidia_module_loaded; then
        ok "NVIDIA kernel module is loaded."
    elif gpu_line_has_nvidia "$gpu_line"; then
        warn "NVIDIA GPU detected but the proprietary 'nvidia' module is not loaded."
        info "Hyprland runs on nouveau/NVK. Kepler GPUs (e.g. GT 710) only have the"
        info "Xorg-only 470xx proprietary branch, which cannot run Hyprland/Wayland —"
        info "stay on nouveau/NVK for those cards. For Maxwell/Pascal/Volta/Turing+"
        info "cards you may evaluate: sudo ./scripts/fedora/nvidia-driver.sh (then reboot)."
    fi
    if drm_render_node_present; then
        ok "DRM render node available."
    else
        warn "No /dev/dri/renderD* device found — Hyprland may fail to start."
    fi

    # ------------------------------------------------------------ repos
    enable_repos

    # ------------------------------------------------------------ packages
    step "Hyprland + DMS desktop package group"
    install_pkg_section "$USER_APPS_DOC" hyprland

    step "Login manager package group (greetd + dux-greeter + SDDM)"
    install_pkg_section "$USER_APPS_DOC" hyprland-login

    # ------------------------------------------------------- login configs
    if [[ $DM_CHOICE == "none" ]]; then
        step "Login manager setup skipped (--no-greeter)"
    else
        step "Writing SDDM Wayland config (SDDM stays installed as fallback)"
        write_sddm_wayland_config

        if [[ $DM_CHOICE == "greetd" ]]; then
            step "Writing greetd + DMS greeter config (default login manager)"
            write_greetd_dms_config
            set_display_manager greetd
            ok "greetd + DMS greeter set as default login manager."
        else
            step "Setting SDDM as default login manager (--sddm)"
            set_display_manager sddm
            ok "SDDM set as default login manager."
        fi
    fi

    # ------------------------------------------------------ systemd target
    step "Default systemd target"
    run systemctl set-default graphical.target

    # ------------------------------------------------- user services
    step "User services (dms + dfiles for Hyprland only + dsearch — enabled before first login)"

    # DMS must only start with a Hyprland session, never with GNOME (which uses
    # graphical-session.target too). Hyprland's launcher starts
    # hyprland-session.target; the UWSM bridge below makes UWSM do the same.
    if [[ -d $TARGET_HOME && -f /usr/lib/systemd/user/dms.service ]]; then
        ensure_user_systemd_tree
        run_as_user rm -f "$TARGET_HOME/.config/systemd/user/graphical-session.target.wants/dms.service"
        enable_user_unit dms.service hyprland-session.target
        # UWSM runs Hyprland from wayland-wm@hyprland.desktop.service, where
        # MANAGERPID makes Hyprland skip starting hyprland-session.target.
        # Bridge it from the WM service (not the session target: that target
        # is ordered Before=graphical-session.target and would cycle).
        write_user_dropin "wayland-wm@hyprland.desktop.service" \
            "10-hyprland-session.conf" \
            "[Unit]
Wants=hyprland-session.target"
    else
        warn "Cannot enable dms.service (home or unit missing)."
    fi
    if [[ -f /usr/lib/systemd/user/dfiles.service ]]; then
        enable_user_unit dfiles.service hyprland-session.target
    else
        warn "Cannot enable dfiles.service (unit missing)."
    fi
    enable_user_unit dsearch.service default.target

    # ------------------------------------------------------ user groups
    step "User groups (input / greeter)"
    local g
    for g in input greeter; do
        ensure_user_in_group "$g" || true
    done

    # ------------------------------------------------------------- summary
    echo
    ok "Next steps:"
    echo "  1) (Optional) Install the Hyprland/Dux Files dotfiles: ./scripts/fedora/dotfiles.sh   (no sudo)"
    echo "  2) Reboot:                                    sudo systemctl reboot"
    echo "  3) At the login screen pick:                  Hyprland (uwsm-managed)"
    echo "  4) Switch login manager later:                sudo ./scripts/fedora/switch-login.sh {greetd|sddm|gdm}"
    echo "  5) Final checks:                              sudo ./scripts/fedora/verify-hyprland.sh"
    echo
    info "Notes:"
    info "  - GNOME base packages (media, apps, fonts, dev, KVM, system) stay in the GNOME base setup."
    info "  - SDDM stays installed as a fallback (switch anytime with scripts/fedora/switch-login.sh)."
    info "  - sshd is installed by the GNOME base but NOT enabled (enable with: systemctl enable --now sshd)."
    info "  - Your existing GNOME session stays available at the login screen."
    stage_done "Hyprland add-on complete"
}

main "$@"
