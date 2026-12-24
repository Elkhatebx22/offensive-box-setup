#!/usr/bin/env bash
# =============================================================================
#  install-hyprland.sh — smart Fedora 45 Hyprland / DMS setup path
#
#  GNOME is optional. Instead of requiring the GNOME first-run base, this path
#  runs only what Hyprland/DMS needs:
#    preflight update choice (upgrade + refresh / metadata refresh only / skip)
#    repos      RPM Fusion + OpenH264 + media codecs
#    shell      zsh + autosuggestions + kitty nightly (Arabic bidi) + configs
#    nvidia     optional NVIDIA proprietary driver (auto branch)
#    hyprland   COPRs + Hyprland/DMS packages + greetd/SDDM login manager setup
#    dotfiles   optional Hyprland/Dux Files dotfiles + clean desktop defaults
#               (runs as the desktop user, no sudo)
#    verify     Hyprland/DMS verification report
#
#  Every selected stage is shown with its description and exact command before
#  anything runs, and you can customize the plan or skip individual stages.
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
AUTO_YES=0
UPDATE_CHOICE=""
WITH_NVIDIA=0
DM_CHOICE="greetd"
DOTFILES_DEFAULT=1
FORCE_DOTFILES=0

usage() {
    cat <<EOF
Usage: sudo $0 [options]

Sets up or updates Hyprland + DMS on Fedora 45. GNOME is optional; the plan
includes the shared repos/shell stages needed by Hyprland (RPM Fusion + media
codecs, zsh + kitty nightly), the Hyprland/DMS stack, login manager, optional
dotfiles, and verification.

Interactive flow:
  1. Scans installed desktops, login manager, and launchers.
  2. Asks whether to upgrade + refresh repos, refresh repo metadata only, or
     skip updates before any installation.
  3. Shows the plan (each stage's description + exact command) and asks to
     confirm, customize, or quit. Then asks before each stage: Run / Skip /
     Quit (unless --yes or --dry-run).

Options:
  --dry-run     Preview every stage without changing the system.
  --nvidia      Include scripts/fedora/nvidia-driver.sh (branch auto) before
                Hyprland. Refused for Kepler/470xx (Xorg-only, cannot run Hyprland).
  --greetd      Use greetd + DMS greeter as the login manager (default).
  --sddm        Use SDDM (Wayland) as the login manager instead.
  --no-greeter  Do not write login configs or switch the display manager.
  --dotfiles    Include Hyprland/Dux Files dotfiles + clean desktop defaults
                (default; runs as the desktop user, no sudo).
  --no-dotfiles Skip the dotfiles stage.
  --force-dotfiles
                Overwrite modified dotfiles when a .orig-f45 backup exists.
  --update      Preflight: dnf upgrade --refresh.
  --refresh-only Preflight: dnf makecache --refresh (no package upgrades).
  --no-update   Preflight: skip updates.
  --yes, -y     Accept the plan and every stage without prompting.
  -h, --help    Show this help.

The scripts are idempotent: re-running skips already-installed packages.
EOF
}

for a in "$@"; do
    case $a in
        --dry-run)        DRY_RUN=1 ;;
        --yes|-y)         AUTO_YES=1 ;;
        --nvidia)         WITH_NVIDIA=1 ;;
        --greetd)         DM_CHOICE="greetd" ;;
        --sddm)           DM_CHOICE="sddm" ;;
        --no-greeter)     DM_CHOICE="none" ;;
        --dotfiles)       DOTFILES_DEFAULT=1 ;;
        --no-dotfiles)    DOTFILES_DEFAULT=0 ;;
        --force-dotfiles) FORCE_DOTFILES=1; DOTFILES_DEFAULT=1 ;;
        --update)         UPDATE_CHOICE="upgrade" ;;
        --refresh-only)   UPDATE_CHOICE="refresh" ;;
        --no-update)      UPDATE_CHOICE="skip" ;;
        -h|--help)        usage; exit 0 ;;
        *) echo "Unknown option: $a" >&2; usage >&2; exit 1 ;;
    esac
done

# shellcheck source=../lib/fedora/common.sh
source "$ROOT_DIR/lib/fedora/common.sh"
# shellcheck source=../lib/fedora/detect.sh
source "$ROOT_DIR/lib/fedora/detect.sh"
# shellcheck source=../lib/fedora/orchestrator.sh
source "$ROOT_DIR/lib/fedora/orchestrator.sh"

ORCH_OPT_NVIDIA=$WITH_NVIDIA
ORCH_DOTFILES_DEFAULT=$DOTFILES_DEFAULT
ORCH_FORCE_DOTFILES=$FORCE_DOTFILES
ORCH_DM_CHOICE=$DM_CHOICE
ORCH_DRY_RUN=$DRY_RUN
ORCH_AUTO_YES=$AUTO_YES
ORCH_INTERACTIVE=0
if [[ -t 0 ]]; then
    ORCH_INTERACTIVE=1
fi
if [[ -n $UPDATE_CHOICE ]]; then
    ORCH_UPDATE_MODE=$UPDATE_CHOICE
    ORCH_UPDATE_MODE_ASK=0
else
    ORCH_UPDATE_MODE="upgrade"
    if (( AUTO_YES )); then ORCH_UPDATE_MODE_ASK=0; else ORCH_UPDATE_MODE_ASK=1; fi
fi

if (( ! ORCH_INTERACTIVE && ! DRY_RUN && ! AUTO_YES )); then
    printf 'Non-interactive input detected. Re-run in a terminal, or pass --yes (optionally with --update, --refresh-only, or --no-update).\n' >&2
    exit 1
fi

stage_init "Fedora 45 Hyprland/DMS setup — smart path"
detect_target_user
detect_fedora_state "$TARGET_HOME"
print_detected_state
if (( ! DETECT_GNOME )); then
    info "GNOME Shell not detected — standalone Hyprland/DMS path will include its required repos + shell stages."
fi

orch_apply_preset_hyprland
if ! orch_ensure_update_mode; then
    info "Plan cancelled — nothing was changed."
    exit 0
fi
orch_build_plan
orch_print_plan_preview
if (( ${#ORCH_PLAN[@]} == 0 )); then
    die "No stages selected."
fi
if ! orch_confirm_plan_actions; then
    info "Plan cancelled — nothing was changed."
    exit 0
fi

if ! orch_execute_plan; then
    banner "Setup finished — some stages failed"
    echo "  • Review the ✗ lines above. Logs: $LOG_DIR/"
    echo "  • Orchestrator log: $CURRENT_LOG"
    exit 1
fi

stage_was_ran() {
    local want=$1 stage
    for stage in "${ORCH_RAN[@]}"; do
        [[ $stage == "$want" ]] && return 0
    done
    return 1
}

if (( ORCH_DRY_RUN )); then
    banner "Dry run complete — no changes made"
else
    banner "Hyprland/DMS setup complete"
fi
info "Orchestrator log: $CURRENT_LOG"
if stage_was_ran hyprland; then
    echo "  • Reboot, then select 'Hyprland (uwsm-managed)' at the login screen."
    echo "  • GNOME (if installed) remains selectable at the login screen."
    echo "  • Switch login manager later: sudo $SCRIPTS_DIR/switch-login.sh {greetd|sddm|gdm}"
fi
if stage_was_ran dotfiles; then
    echo "  • Dotfiles applied for ${TARGET_USER}; Super+Shift+B toggles the DMS bar/dock/corners."
fi
if stage_was_ran verify_hyprland; then
    echo "  • Re-run verification: sudo $SCRIPTS_DIR/verify-hyprland.sh"
fi
echo "  • Controls, DMS settings, and troubleshooting: see docs/hyprland-dms-guide.md."
