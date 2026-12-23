#!/usr/bin/env bash
# =============================================================================
#  install-hyprland.sh  (Hyprland add-on)
#  Prepares Hyprland + DMS beside an existing GNOME workstation setup.
#
#  Prerequisite: run the GNOME workstation base first (from the repo root):
#      sudo ./scripts/install-fedora.sh
#
#  This add-on only runs:
#    hyprland-dms.sh     COPRs + Hyprland/DMS packages + greetd/SDDM login prep
#    verify-hyprland.sh  Hyprland/DMS add-on verification
#
#  Base packages (RPM Fusion + media codecs, apps/fonts, dev, KVM, system
#  utilities, services) belong to the GNOME edition and are NOT repeated here.
#
#  Optional extras (run manually from the repo root):
#    ./scripts/fedora/nvidia-driver.sh   NVIDIA driver before first Hyprland login
#    ./scripts/fedora/dotfiles.sh        Hyprland/Thunar dotfiles (run without sudo)
#    ./scripts/fedora/switch-login.sh    Switch between greetd / SDDM / GDM after setup
#
#  Usage:
#    sudo ./scripts/install-hyprland.sh [options]
# =============================================================================
set -euo pipefail

# shellcheck disable=SC2034  # read by sourced lib helpers
EDITION="hyprland"
# shellcheck disable=SC2034  # read by sourced lib helpers
SCRIPT_NAME="install-hyprland"
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DRY_RUN=0
WITH_NVIDIA=0
DM_MODE=""

usage() {
    cat <<EOF
Usage: sudo $0 [options]

Prepares Hyprland + DMS alongside an existing GNOME workstation setup.
Run the GNOME base first (from the repo root):
  sudo ./scripts/install-fedora.sh

Options:
  --dry-run     Preview every step without changing the system.
  --nvidia      Run scripts/fedora/nvidia-driver.sh (branch auto) before the Hyprland prep.
                Refused for Kepler/470xx (Xorg-only, cannot run Hyprland).
  --sddm        Make SDDM (Wayland) the default login manager instead of greetd.
  --no-greeter  Do not write login configs or switch the display manager.
  -h, --help    Show this help.

Optional extras not run by this orchestrator:
  ./scripts/fedora/nvidia-driver.sh   (unless --nvidia is given)
  ./scripts/fedora/dotfiles.sh        (run as your normal user, without sudo)
  ./scripts/fedora/switch-login.sh    (switch greetd/SDDM/GDM later)

The scripts are idempotent: re-running skips already-installed packages.
EOF
}

for a in "$@"; do
    case $a in
        --dry-run)    DRY_RUN=1 ;;
        --nvidia)     WITH_NVIDIA=1 ;;
        --sddm)       DM_MODE="sddm" ;;
        --no-greeter) DM_MODE="none" ;;
        -h|--help)    usage; exit 0 ;;
        *) echo "Unknown option: $a" >&2; usage >&2; exit 1 ;;
    esac
done

# shellcheck source=../lib/fedora/common.sh
source "$ROOT_DIR/lib/fedora/common.sh"

stage_init "Fedora 45 Hyprland/DMS add-on — beside GNOME workstation"

if ! pkg_installed gnome-shell; then
    warn "GNOME Shell not detected — run the GNOME workstation base first:"
    warn "  sudo $ROOT_DIR/scripts/install-fedora.sh"
fi

COMMON_ARGS=()
if (( DRY_RUN )); then COMMON_ARGS+=(--dry-run); fi

if (( WITH_NVIDIA )); then
    info "Optional: NVIDIA proprietary driver (auto branch)"
    bash "$SCRIPTS_DIR/nvidia-driver.sh" --branch auto "${COMMON_ARGS[@]}"
fi

info "Hyprland + DMS prep (COPRs, packages, login manager)"
HYPR_ARGS=("${COMMON_ARGS[@]}")
if [[ $DM_MODE == "sddm" ]]; then HYPR_ARGS+=(--sddm); fi
if [[ $DM_MODE == "none" ]]; then HYPR_ARGS+=(--no-greeter); fi
bash "$SCRIPTS_DIR/hyprland-dms.sh" "${HYPR_ARGS[@]}"

if (( DRY_RUN )); then
    info "[dry-run] would run: verify-hyprland.sh"
    banner "Dry run complete — no changes made"
    info "Log: $CURRENT_LOG"
    exit 0
fi

info "Verification"
if bash "$SCRIPTS_DIR/verify-hyprland.sh"; then
    stage_done "Hyprland add-on complete — GNOME base preserved"
    echo "  • Optional dotfiles: ./scripts/fedora/dotfiles.sh (as your normal user, no sudo)"
    echo "  • Reboot, then select 'Hyprland (uwsm-managed)' at the login screen."
    echo "  • GNOME remains selectable at the login screen."
    echo "  • Re-run verification: sudo ./scripts/fedora/verify-hyprland.sh"
else
    banner "Setup finished — some checks failed"
    echo "  • Review the ✗ lines above. Logs: $LOG_DIR/"
    echo "  • Orchestrator log: $CURRENT_LOG"
    exit 1
fi
