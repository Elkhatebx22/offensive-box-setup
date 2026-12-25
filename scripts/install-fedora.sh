#!/usr/bin/env bash
# =============================================================================
#  install-fedora.sh — smart, dynamic Fedora 45 workstation setup
#
#  Scans installed desktops / login managers / launchers, then asks what you
#  want before changing anything:
#    * GNOME + apps only
#    * Hyprland / DMS only (GNOME stages skipped)
#    * Both desktops
#    * Customize stages, extras, login manager, NVIDIA, dotfiles, update mode
#    * Verify only
#
#  Before any installation it asks whether to:
#    1. upgrade packages + refresh repos (dnf upgrade --refresh)
#    2. refresh repo metadata only        (dnf makecache --refresh)
#    3. skip updates
#
#  Every stage is previewed (description + exact command) before it runs, with
#  an interactive Run / Skip / Quit prompt unless --yes or --dry-run is used.
#
#  Existing per-stage flags are preserved:
#    --optional --lms --flatpak --third-party --spotify --spicetify
#    --pentest --appearance --vencord --local-apps
#  New smart-flow flags:
#    --gnome | --hyprland | --both      Pin the desktop path
#    --update | --refresh-only | --no-update  Pin the preflight update choice
#    --nvidia                           Include NVIDIA driver (auto branch)
#    --greetd | --sddm | --no-greeter   Hyprland login-manager choice
#    --dotfiles | --no-dotfiles | --force-dotfiles
#    --yes, -y                          Non-interactive: accept the plan
#    --dry-run                          Preview every stage; no system changes
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

DRY_RUN=0
AUTO_YES=0
MODE_CHOICE=""
UPDATE_CHOICE=""
WITH_OPTIONAL=0
WITH_LMS=0
WITH_FLATPAK=0
WITH_THIRD_PARTY=0
WITH_SPOTIFY=0
WITH_SPICETIFY=0
WITH_PENTEST=0
WITH_APPEARANCE=0
WITH_VENCORD=0
WITH_LOCAL_APPS=0
WITH_NVIDIA=0
DOTFILES_DEFAULT=1
FORCE_DOTFILES=0
DM_CHOICE="greetd"

usage() {
    cat <<EOF
Usage: sudo $0 [options]

Smart Fedora 45 workstation setup for GNOME and/or Hyprland/DMS.

Interactive flow:
  1. Scans installed desktops (GNOME, Hyprland, DMS), login manager, and
     launchers/apps.
  2. Asks whether to upgrade + refresh repos, refresh repo metadata only, or
     skip updates before any installation.
  3. Offers a short dynamic main menu based on what is installed:
       - GNOME + apps (or update GNOME)
       - Hyprland / DMS (GNOME stages skipped)
       - Both desktops
       - Customize stages, extras, login manager, NVIDIA, dotfiles & update mode
       - Verify only (when a desktop is installed)
  4. Shows exactly what each selected stage will do (description + command)
     and asks to confirm, customize, or quit. Then asks before each stage:
     Run / Skip / Quit (unless --yes or --dry-run).

Options (all interactive choices can be pinned from the command line):
  --gnome, --hyprland, --both
                 Choose the desktop path without showing the main menu.
  --update       Preflight: dnf upgrade --refresh.
  --refresh-only Preflight: dnf makecache --refresh (no package upgrades).
  --no-update    Preflight: skip updates.
  --nvidia       Include the NVIDIA proprietary driver (auto branch;
                 refused for Kepler/470xx) in GNOME/Hyprland plans.
  --greetd       Hyprland login manager: greetd + DMS greeter (default).
  --sddm         Hyprland login manager: SDDM Wayland.
  --no-greeter   Hyprland packages only; keep the current display manager.
  --dotfiles     Include Hyprland dotfiles + clean desktop defaults (default
                 for Hyprland paths; runs as the desktop user).
  --no-dotfiles  Skip the Hyprland dotfiles stage.
  --force-dotfiles
                 Overwrite modified dotfiles when a .orig-f45 backup exists.
  --optional     Include optional dev packages [dev-optional] (Java 25, Maven).
  --lms          Include native Frappe/LMS stack [dev-lms] (MariaDB, Valkey).
  --flatpak      Include optional system Flatpak apps [flatpak].
  --third-party  Install opt-in third-party RPM apps (Tailscale, VS Code).
  --spotify      Install Spotify (system Flatpak from Flathub).
  --spicetify    Install Spotify + Spicetify CLI/Marketplace.
  --pentest      Install the opt-in security / web bug-bounty toolchain.
  --appearance   Apply the saved GNOME desktop look (GNOME/both paths only;
                 rejected for Hyprland-only plans).
  --vencord      Install Vencord Installer CLI, patch Discord, apply preset.
  --local-apps   Install pinned local/third-party apps.
  --yes, -y      Accept the plan and every stage without prompting. Useful for
                 non-interactive runs together with --gnome/--hyprland/--both.
  --dry-run      Preview every stage without changing the system.
  -h, --help     Show this help.

The scripts are idempotent: re-running skips already-installed packages.
EOF
}

while (($#)); do
    case $1 in
        --dry-run)       DRY_RUN=1 ;;
        --yes|-y)        AUTO_YES=1 ;;
        --gnome)         MODE_CHOICE="gnome" ;;
        --hyprland)      MODE_CHOICE="hyprland" ;;
        --both)          MODE_CHOICE="both" ;;
        --update)        UPDATE_CHOICE="upgrade" ;;
        --refresh-only)  UPDATE_CHOICE="refresh" ;;
        --no-update)     UPDATE_CHOICE="skip" ;;
        --optional)      WITH_OPTIONAL=1 ;;
        --lms)           WITH_LMS=1 ;;
        --flatpak)       WITH_FLATPAK=1 ;;
        --third-party)   WITH_THIRD_PARTY=1 ;;
        --spotify)       WITH_SPOTIFY=1 ;;
        --spicetify)     WITH_SPICETIFY=1 ;;
        --pentest)       WITH_PENTEST=1 ;;
        --appearance)    WITH_APPEARANCE=1 ;;
        --vencord)       WITH_VENCORD=1 ;;
        --local-apps)    WITH_LOCAL_APPS=1 ;;
        --nvidia)        WITH_NVIDIA=1 ;;
        --greetd)        DM_CHOICE="greetd" ;;
        --sddm)          DM_CHOICE="sddm" ;;
        --no-greeter)    DM_CHOICE="none" ;;
        --dotfiles)      DOTFILES_DEFAULT=1 ;;
        --no-dotfiles)   DOTFILES_DEFAULT=0 ;;
        --force-dotfiles) FORCE_DOTFILES=1; DOTFILES_DEFAULT=1 ;;
        -h|--help)       usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
    shift
done

# shellcheck source=../lib/fedora/common.sh
source "$ROOT_DIR/lib/fedora/common.sh"
# shellcheck source=../lib/fedora/detect.sh
source "$ROOT_DIR/lib/fedora/detect.sh"
# shellcheck source=../lib/fedora/orchestrator.sh
source "$ROOT_DIR/lib/fedora/orchestrator.sh"

ORCH_OPT_OPTIONAL=$WITH_OPTIONAL
ORCH_OPT_LMS=$WITH_LMS
ORCH_OPT_FLATPAK=$WITH_FLATPAK
ORCH_OPT_THIRD_PARTY=$WITH_THIRD_PARTY
ORCH_OPT_SPOTIFY=$WITH_SPOTIFY
ORCH_OPT_SPICETIFY=$WITH_SPICETIFY
ORCH_OPT_PENTEST=$WITH_PENTEST
ORCH_OPT_APPEARANCE=$WITH_APPEARANCE
ORCH_OPT_VENCORD=$WITH_VENCORD
ORCH_OPT_LOCAL_APPS=$WITH_LOCAL_APPS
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
    printf 'Non-interactive input detected. Re-run in a terminal, or pass --yes with --gnome, --hyprland, or --both.\n' >&2
    exit 1
fi

stage_init "Fedora 45 smart setup — GNOME / Hyprland / DMS"
detect_target_user
detect_fedora_state "$TARGET_HOME"
print_detected_state

apply_mode_preset() {
    case $1 in
        gnome)    orch_apply_preset_gnome ;;
        hyprland) orch_apply_preset_hyprland ;;
        both)     orch_apply_preset_both ;;
        *)        die "Unknown mode preset: $1" ;;
    esac
}

if [[ -n $MODE_CHOICE ]]; then
    apply_mode_preset "$MODE_CHOICE"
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
elif (( ORCH_INTERACTIVE && ! AUTO_YES )); then
    if ! orch_ensure_update_mode; then
        info "Plan cancelled — nothing was changed."
        exit 0
    fi
    if ! orch_smart_choose; then
        info "Plan cancelled — nothing was changed."
        exit 0
    fi
else
    apply_mode_preset "$(orch_default_mode_from_detection)"
    if ! orch_ensure_update_mode; then
        die "Could not determine the preflight update mode."
    fi
    orch_build_plan
    orch_print_plan_preview
    if (( ${#ORCH_PLAN[@]} == 0 )); then
        die "No stages selected."
    fi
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
    banner "Fedora setup complete"
fi
info "Orchestrator log: $CURRENT_LOG"
if stage_was_ran clipboard || stage_was_ran appearance || stage_was_ran apps; then
    echo "  • Re-login to refresh the GNOME session (GPaste, extensions, env, uresourced)."
fi
if stage_was_ran shell; then
    echo "  • Open a new kitty window (or run: exec zsh) to enable zsh autosuggestions and Arabic bidi layout."
    echo "  • Kitty shortcuts: see docs/kitty-shortcuts.md."
fi
if stage_was_ran clipboard; then
    echo "  • GNOME clipboard history: Super+V (GNOME notifications moved to Super+M)."
fi
if stage_was_ran clipboard || stage_was_ran appearance; then
    echo "  • GNOME shortcuts (shell, dock, clipboard): see docs/gnome-shortcuts.md."
fi
if stage_was_ran hyprland; then
    echo "  • Reboot, then select 'Hyprland (uwsm-managed)' at the login screen (GNOME stays selectable)."
    echo "  • Hyprland/DMS controls and troubleshooting: see docs/hyprland-dms-guide.md."
fi
if stage_was_ran dotfiles; then
    echo "  • Hyprland dotfiles + clean desktop applied; Super+Shift+B toggles the DMS bar/dock/corners."
fi
if stage_was_ran verify_gnome; then
    echo "  • Re-run GNOME verification: sudo $SCRIPTS_DIR/99-verify.sh"
fi
if stage_was_ran verify_hyprland; then
    echo "  • Re-run Hyprland verification: sudo $SCRIPTS_DIR/verify-hyprland.sh"
fi
