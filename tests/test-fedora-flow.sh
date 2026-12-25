#!/usr/bin/env bash
# =============================================================================
#  test-fedora-flow.sh — non-destructive tests for the smart Fedora flow:
#    * lib/fedora/detect.sh detection overrides
#    * lib/fedora/orchestrator.sh presets, toggles, previews, menus, executor
#    * installer CLI help / non-interactive guard
#    * dashboard dynamic Fedora menu
#    * Hyprland DMS autostart (no duplicate MPRIS proxy)
#    * dotfiles/hypr/scripts/desktop-mode.sh clean/normal/toggle
#
#  Run as your normal user (no sudo, no network, no system changes):
#      bash tests/test-fedora-flow.sh
#
#  All temporary state lives under one mktemp directory removed on exit.
# =============================================================================
set -euo pipefail

TEST_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/offensive-box-setup-fedora-flow-tests.XXXXXX")

cleanup() {
    rm -rf -- "$WORK"
    return 0
}
trap cleanup EXIT

TESTS_PASSED=0
TESTS_FAILED=0

pass() {
    TESTS_PASSED=$((TESTS_PASSED + 1))
    printf 'ok   - %s\n' "$1"
}

fail() {
    TESTS_FAILED=$((TESTS_FAILED + 1))
    printf 'FAIL - %s\n' "$1" >&2
}

section() {
    printf '\n# %s\n' "$1"
}

check_eq() {
    local desc=$1 got=$2 want=$3
    if [[ $got == "$want" ]]; then
        pass "$desc"
    else
        fail "$desc (got: ${got@Q}, want: ${want@Q})"
    fi
}

check_contains() {
    local desc=$1 haystack=$2 needle=$3
    if [[ $haystack == *"$needle"* ]]; then
        pass "$desc"
    else
        fail "$desc (missing: ${needle@Q}; got: ${haystack@Q})"
    fi
}

check_not_contains() {
    local desc=$1 haystack=$2 needle=$3
    if [[ $haystack != *"$needle"* ]]; then
        pass "$desc"
    else
        fail "$desc (unexpected: ${needle@Q}; got: ${haystack@Q})"
    fi
}

# ---------------------------------------------------------------------------
section "detection fixtures"
# ---------------------------------------------------------------------------
DETECT_ROOT="$WORK/detect"
mkdir -p \
    "$DETECT_ROOT/cmd-common" "$DETECT_ROOT/cmd-empty" \
    "$DETECT_ROOT/apps" "$DETECT_ROOT/apps-empty" \
    "$DETECT_ROOT/flatpak-apps" "$DETECT_ROOT/flatpak-empty" \
    "$DETECT_ROOT/home/.local/share/applications" "$DETECT_ROOT/home-empty" \
    "$DETECT_ROOT/wayland-files" "$DETECT_ROOT/wayland-empty" \
    "$DETECT_ROOT/xsessions-empty" \
    "$DETECT_ROOT/units" "$DETECT_ROOT/units-empty"

printf '#!/bin/sh\n' > "$DETECT_ROOT/cmd-common/kitty"
chmod 0755 "$DETECT_ROOT/cmd-common/kitty"
: > "$DETECT_ROOT/apps/dev.duxlabs.files.desktop"
: > "$DETECT_ROOT/flatpak-apps/md.obsidian.Obsidian.desktop"
: > "$DETECT_ROOT/home/.local/share/applications/discord.desktop"
: > "$DETECT_ROOT/wayland-files/gnome.desktop"
: > "$DETECT_ROOT/wayland-files/hyprland-uwsm.desktop"

printf '%s\n' gnome-shell hyprland dms dux-search > "$DETECT_ROOT/rpmdb-both"
printf '%s\n' hyprland dms dux-search > "$DETECT_ROOT/rpmdb-hypr"
printf '%s\n' gnome-shell > "$DETECT_ROOT/rpmdb-gnome"
: > "$DETECT_ROOT/rpmdb-empty"

for dm in gdm greetd sddm; do
    : > "$DETECT_ROOT/units/${dm}.service"
    ln -s "$DETECT_ROOT/units/${dm}.service" "$DETECT_ROOT/link-${dm}"
done
ln -s "$DETECT_ROOT/units/missing.service" "$DETECT_ROOT/link-missing"

run_detect() {
    # run_detect <rpmdb> <apps> <flatpak> <home> <wayland> <xsessions> <units> <link> <expr>
    local rpmdb=$1 apps=$2 flatpak=$3 home=$4 wayland=$5 xsessions=$6 units=$7 link=$8 expr=$9
    local cmd=$DETECT_ROOT/cmd-empty
    [[ $rpmdb == *both* || $rpmdb == *gnome* ]] && cmd=$DETECT_ROOT/cmd-common
    FEDORA_DETECT_RPM_DB="$rpmdb" \
    FEDORA_APPLICATIONS_DIR="$apps" \
    FEDORA_FLATPAK_APPLICATIONS_DIR="$flatpak" \
    FEDORA_DETECT_HOME="$home" \
    FEDORA_WAYLAND_SESSION_DIR="$wayland" \
    FEDORA_XSESSION_DIR="$xsessions" \
    FEDORA_SYSTEMD_UNIT_DIR="$units" \
    FEDORA_DISPLAY_MANAGER_LINK="$link" \
    FEDORA_DETECT_CMD_DIR="$cmd" \
    bash -c '
        set -euo pipefail
        source "$1"
        detect_fedora_state "$2"
        eval "$3"
    ' _ "$REPO_ROOT/lib/fedora/detect.sh" "$home" "$expr"
}

state_both=$(run_detect "$DETECT_ROOT/rpmdb-both" "$DETECT_ROOT/apps" \
    "$DETECT_ROOT/flatpak-apps" "$DETECT_ROOT/home" \
    "$DETECT_ROOT/wayland-empty" "$DETECT_ROOT/xsessions-empty" \
    "$DETECT_ROOT/units" "$DETECT_ROOT/link-gdm" \
    'printf "%s|%s|%s|%s|%s|%s|%s|%s|%s" "$DETECT_DESKTOP_MODE" "$DETECT_GNOME" "$DETECT_HYPRLAND" "$DETECT_DMS" "$DETECT_DISPLAY_MANAGER" "${DETECT_DISPLAY_MANAGERS[*]}" "${DETECT_LAUNCHERS[*]}" "$DETECT_DESKTOP_ENTRY_COUNT" "$(detect_launchers_summary)"')
check_eq "detect: both desktops, gdm, and launchers" "$state_both" \
    "both|1|1|1|gdm|gdm greetd sddm|kitty Dux Files Dux Search Obsidian Discord|3|kitty, Dux Files, Dux Search, Obsidian, Discord"

state_hypr=$(run_detect "$DETECT_ROOT/rpmdb-hypr" "$DETECT_ROOT/apps-empty" \
    "$DETECT_ROOT/flatpak-empty" "$DETECT_ROOT/home-empty" \
    "$DETECT_ROOT/wayland-empty" "$DETECT_ROOT/xsessions-empty" \
    "$DETECT_ROOT/units" "$DETECT_ROOT/link-greetd" \
    'printf "%s|%s|%s|%s|%s|%s|%s" "$DETECT_DESKTOP_MODE" "$DETECT_GNOME" "$DETECT_HYPRLAND" "$DETECT_DMS" "$DETECT_DISPLAY_MANAGER" "${DETECT_LAUNCHERS[*]}" "$DETECT_DESKTOP_ENTRY_COUNT"')
check_eq "detect: standalone Hyprland/DMS without GNOME" "$state_hypr" \
    "hyprland|0|1|1|greetd|Dux Search|0"

state_gnome=$(run_detect "$DETECT_ROOT/rpmdb-gnome" "$DETECT_ROOT/apps-empty" \
    "$DETECT_ROOT/flatpak-empty" "$DETECT_ROOT/home-empty" \
    "$DETECT_ROOT/wayland-empty" "$DETECT_ROOT/xsessions-empty" \
    "$DETECT_ROOT/units-empty" "$DETECT_ROOT/link-sddm" \
    'printf "%s|%s|%s|%s|%s|%s" "$DETECT_DESKTOP_MODE" "$DETECT_GNOME" "$DETECT_HYPRLAND" "$DETECT_DMS" "$DETECT_DISPLAY_MANAGER" "${DETECT_DISPLAY_MANAGERS[*]}"')
check_eq "detect: GNOME-only desktop with no installed DM units" "$state_gnome" \
    "gnome|1|0|0|sddm|"

state_none=$(run_detect "$DETECT_ROOT/rpmdb-empty" "$DETECT_ROOT/apps-empty" \
    "$DETECT_ROOT/flatpak-empty" "$DETECT_ROOT/home-empty" \
    "$DETECT_ROOT/wayland-empty" "$DETECT_ROOT/xsessions-empty" \
    "$DETECT_ROOT/units-empty" "$DETECT_ROOT/link-missing" \
    'printf "%s|%s|%s|%s|%s|%s|%s|%s|%s" "$DETECT_DESKTOP_MODE" "$DETECT_GNOME" "$DETECT_HYPRLAND" "$DETECT_DMS" "$DETECT_DISPLAY_MANAGER" "${DETECT_DISPLAY_MANAGERS[*]}" "$DETECT_DESKTOP_ENTRY_COUNT" "$(detect_launchers_summary)" "$(detect_desktop_summary)"')
check_eq "detect: empty machine is mode none" "$state_none" \
    "none|0|0|0|unknown||0|none of the known launchers found|GNOME: not installed · Hyprland: not installed · DMS: not installed · login: unknown"

state_sessions=$(run_detect "$DETECT_ROOT/rpmdb-empty" "$DETECT_ROOT/apps-empty" \
    "$DETECT_ROOT/flatpak-empty" "$DETECT_ROOT/home-empty" \
    "$DETECT_ROOT/wayland-files" "$DETECT_ROOT/xsessions-empty" \
    "$DETECT_ROOT/units-empty" "$DETECT_ROOT/link-missing" \
    'printf "%s|%s|%s|%s" "$DETECT_DESKTOP_MODE" "$DETECT_GNOME" "$DETECT_HYPRLAND" "$DETECT_DMS"')
check_eq "detect: wayland session files detect GNOME + Hyprland" "$state_sessions" \
    "both|1|1|0"

detect_report=$(run_detect "$DETECT_ROOT/rpmdb-both" "$DETECT_ROOT/apps" \
    "$DETECT_ROOT/flatpak-apps" "$DETECT_ROOT/home" \
    "$DETECT_ROOT/wayland-empty" "$DETECT_ROOT/xsessions-empty" \
    "$DETECT_ROOT/units" "$DETECT_ROOT/link-gdm" \
    'print_detected_state')
check_contains "print_detected_state shows installed desktops" "$detect_report" \
    "GNOME installed · Hyprland installed · DMS installed"
check_contains "print_detected_state shows current + installed login managers" "$detect_report" \
    "Login manager    : gdm (installed: gdm, greetd, sddm)"
check_contains "print_detected_state shows detected launchers and entry count" "$detect_report" \
    "Launchers/apps   : kitty, Dux Files, Dux Search, Obsidian, Discord (3 desktop entries)"

# ---------------------------------------------------------------------------
section "orchestrator presets and toggles"
# ---------------------------------------------------------------------------

orch_eval() {
    bash -c '
        set -euo pipefail
        source "$1"
        banner() { :; }
        warn() { :; }
        info() { :; }
        err() { :; }
        die() { printf "DIE %s\n" "$*" >&2; return 1; }
        shift
        eval "$1"
    ' _ "$REPO_ROOT/lib/fedora/orchestrator.sh" "$1"
}

selected_list='for id in "${ORCH_TOGGLE_ORDER[@]}"; do (( ${ORCH_SELECTED[$id]:-0} )) && printf "%s " "$id"; done'

check_eq "preset hyprland selects shared + Hyprland stages only" \
    "$(orch_eval "orch_apply_preset_hyprland; $selected_list")" \
    "repos shell hyprland dotfiles verify_hyprland "

check_eq "preset hyprland can skip dotfiles" \
    "$(orch_eval "ORCH_DOTFILES_DEFAULT=0; orch_apply_preset_hyprland; $selected_list")" \
    "repos shell hyprland verify_hyprland "

check_eq "preset hyprland includes NVIDIA when requested" \
    "$(orch_eval "ORCH_OPT_NVIDIA=1; orch_apply_preset_hyprland; $selected_list")" \
    "repos shell nvidia hyprland dotfiles verify_hyprland "

check_eq "preset gnome selects the GNOME base stages" \
    "$(orch_eval "orch_apply_preset_gnome; $selected_list")" \
    "repos apps dev kvm system shell clipboard memory verify_gnome "

check_eq "preset both selects GNOME and Hyprland stages" \
    "$(orch_eval "orch_apply_preset_both; $selected_list")" \
    "repos apps dev kvm system shell clipboard memory hyprland dotfiles verify_gnome verify_hyprland "

check_eq "preset gnome includes NVIDIA when requested" \
    "$(orch_eval 'ORCH_OPT_NVIDIA=1; orch_apply_preset_gnome; for id in "${ORCH_TOGGLE_ORDER[@]}"; do (( ${ORCH_SELECTED[$id]:-0} )) && printf "%s " "$id"; done; orch_build_plan; printf "|%s" "${ORCH_PLAN[*]}"')" \
    "repos apps dev kvm system shell clipboard memory nvidia verify_gnome |update repos apps dev kvm system shell clipboard memory nvidia verify_gnome"

check_eq "preset gnome includes appearance when requested" \
    "$(orch_eval "ORCH_OPT_APPEARANCE=1; orch_apply_preset_gnome; $selected_list")" \
    "repos apps dev kvm system shell appearance clipboard memory verify_gnome "

check_eq "preset both includes appearance when requested" \
    "$(orch_eval "ORCH_OPT_APPEARANCE=1; orch_apply_preset_both; $selected_list")" \
    "repos apps dev kvm system shell appearance clipboard memory hyprland dotfiles verify_gnome verify_hyprland "

appearance_hypr=$(orch_eval 'ORCH_OPT_APPEARANCE=1; if orch_apply_preset_hyprland; then printf "accepted"; else printf "rejected"; fi' 2>&1 || true)
check_contains "preset hyprland rejects --appearance with a clear error" "$appearance_hypr" \
    "--appearance requires a GNOME desktop path"
check_contains "preset hyprland reports --appearance rejection" "$appearance_hypr" \
    "rejected"

check_eq "extra flags extend presets without GNOME stages in Hyprland path" \
    "$(orch_eval "ORCH_OPT_FLATPAK=1; ORCH_OPT_OPTIONAL=1; orch_apply_preset_hyprland; $selected_list")" \
    "repos apps flatpak dev optional shell hyprland dotfiles verify_hyprland "

check_eq "toggling hyprland on also enables its shell stage" \
    "$(orch_eval 'orch_reset_selection; orch_toggle_stage hyprland; printf "%s/%s" "${ORCH_SELECTED[hyprland]}" "${ORCH_SELECTED[shell]}"')" \
    "1/1"

check_eq "toggling hyprland off keeps the shared shell stage selected" \
    "$(orch_eval 'orch_reset_selection; orch_toggle_stage hyprland; orch_toggle_stage hyprland; printf "%s/%s" "${ORCH_SELECTED[hyprland]}" "${ORCH_SELECTED[shell]}"')" \
    "0/1"

check_eq "flatpak/vencord toggles imply apps and clear with apps off" \
    "$(orch_eval 'orch_reset_selection; orch_toggle_stage flatpak; orch_toggle_stage vencord; printf "%s/%s/%s/" "${ORCH_SELECTED[apps]}" "${ORCH_SELECTED[flatpak]}" "${ORCH_SELECTED[vencord]}"; orch_toggle_stage apps; printf "%s/%s/%s" "${ORCH_SELECTED[apps]}" "${ORCH_SELECTED[flatpak]}" "${ORCH_SELECTED[vencord]}"')" \
    "1/1/1/0/0/0"

check_eq "optional/lms toggles imply dev and clear with dev off" \
    "$(orch_eval 'orch_reset_selection; orch_toggle_stage optional; orch_toggle_stage lms; printf "%s/%s/%s/" "${ORCH_SELECTED[dev]}" "${ORCH_SELECTED[optional]}" "${ORCH_SELECTED[lms]}"; orch_toggle_stage dev; printf "%s/%s/%s" "${ORCH_SELECTED[dev]}" "${ORCH_SELECTED[optional]}" "${ORCH_SELECTED[lms]}"')" \
    "1/1/1/0/0/0"

check_eq "spotify/spicetify imply repos and are mutually exclusive" \
    "$(orch_eval 'orch_reset_selection; orch_toggle_stage spotify; printf "%s/%s/%s/" "${ORCH_SELECTED[repos]}" "${ORCH_SELECTED[spotify]}" "${ORCH_SELECTED[spicetify]}"; orch_toggle_stage spicetify; printf "%s/%s/%s" "${ORCH_SELECTED[repos]}" "${ORCH_SELECTED[spotify]}" "${ORCH_SELECTED[spicetify]}"')" \
    "1/1/0/1/0/1"

check_eq "turning repos off clears Spotify/Spicetify children" \
    "$(orch_eval 'orch_reset_selection; orch_toggle_stage spicetify; orch_toggle_stage repos; printf "%s/%s/%s" "${ORCH_SELECTED[repos]}" "${ORCH_SELECTED[spotify]}" "${ORCH_SELECTED[spicetify]}"')" \
    "0/0/0"

check_eq "verify preset selects installed desktops and skips updates" \
    "$(orch_eval 'DETECT_GNOME=1; DETECT_HYPRLAND=1; DETECT_DMS=1; orch_apply_preset_verify; orch_build_plan; printf "%s|%s|%s" "$(IFS=,; printf "%s" "${ORCH_PLAN[*]}")" "$ORCH_UPDATE_MODE" "$ORCH_UPDATE_MODE_ASK"')" \
    "verify_gnome,verify_hyprland|skip|0"

check_eq "verify preset falls back to GNOME verify when nothing is detected" \
    "$(orch_eval 'DETECT_GNOME=0; DETECT_HYPRLAND=0; DETECT_DMS=0; orch_apply_preset_verify; orch_build_plan; printf "%s" "${ORCH_PLAN[*]}"')" \
    "verify_gnome"

check_eq "default mode follows detection" \
    "$(orch_eval 'printf "%s/%s/%s/%s" "$(DETECT_DESKTOP_MODE=both; orch_default_mode_from_detection)" "$(DETECT_DESKTOP_MODE=gnome; orch_default_mode_from_detection)" "$(DETECT_DESKTOP_MODE=hyprland; orch_default_mode_from_detection)" "$(DETECT_DESKTOP_MODE=none; orch_default_mode_from_detection)"')" \
    "both/gnome/hyprland/both"

# ---------------------------------------------------------------------------
section "orchestrator plans, previews, and labels"
# ---------------------------------------------------------------------------

check_eq "plan puts update first and NVIDIA before Hyprland" \
    "$(orch_eval 'ORCH_OPT_NVIDIA=1; orch_apply_preset_hyprland; orch_build_plan; printf "%s" "${ORCH_PLAN[*]}"')" \
    "update repos shell nvidia hyprland dotfiles verify_hyprland"

check_eq "skip update mode omits the update stage" \
    "$(orch_eval 'ORCH_UPDATE_MODE=skip; orch_apply_preset_hyprland; orch_build_plan; printf "%s" "${ORCH_PLAN[*]}"')" \
    "repos shell hyprland dotfiles verify_hyprland"

check_eq "refresh update mode previews --refresh-only" \
    "$(orch_eval 'ORCH_UPDATE_MODE=refresh; orch_stage_command_preview update')" \
    "scripts/fedora/00-system-update.sh --refresh-only"

check_eq "upgrade update mode previews the default update stage" \
    "$(orch_eval 'ORCH_UPDATE_MODE=upgrade; orch_stage_command_preview update')" \
    "scripts/fedora/00-system-update.sh"

check_eq "dry-run preview appends --dry-run to stage commands" \
    "$(orch_eval 'ORCH_DRY_RUN=1; ORCH_SELECTED[flatpak]=1; orch_stage_command_preview apps')" \
    "scripts/fedora/02-apps-fonts.sh --flatpak --dry-run"

check_eq "Hyprland preview maps login manager choices" \
    "$(orch_eval 'ORCH_DM_CHOICE=greetd; printf "%s|" "$(orch_stage_command_preview hyprland)"; ORCH_DM_CHOICE=sddm; printf "%s|" "$(orch_stage_command_preview hyprland)"; ORCH_DM_CHOICE=none; printf "%s" "$(orch_stage_command_preview hyprland)"')" \
    "scripts/fedora/hyprland-dms.sh --greetd|scripts/fedora/hyprland-dms.sh --sddm|scripts/fedora/hyprland-dms.sh --no-greeter"

check_eq "dotfiles preview includes force flag and user-run hint" \
    "$(orch_eval 'ORCH_DRY_RUN=1; ORCH_FORCE_DOTFILES=1; orch_stage_command_preview dotfiles')" \
    "scripts/fedora/dotfiles.sh --dry-run --force-dotfiles (as your normal user, no sudo)"

check_eq "shell preview omits --force-dotfiles by default" \
    "$(orch_eval 'orch_stage_command_preview shell')" \
    "scripts/fedora/10-zsh.sh"

check_eq "shell preview includes --force-dotfiles when requested" \
    "$(orch_eval 'ORCH_FORCE_DOTFILES=1; orch_stage_command_preview shell')" \
    "scripts/fedora/10-zsh.sh --force-dotfiles"

check_eq "shell preview composes --force-dotfiles and --dry-run" \
    "$(orch_eval 'ORCH_DRY_RUN=1; ORCH_FORCE_DOTFILES=1; orch_stage_command_preview shell')" \
    "scripts/fedora/10-zsh.sh --force-dotfiles --dry-run"

mkdir -p "$WORK/stub-scripts"
cat > "$WORK/stub-scripts/10-zsh.sh" <<'EOF'
#!/usr/bin/env bash
printf 'ARGV:%s\n' "$*"
EOF

check_eq "shell stage dispatch omits --force-dotfiles by default" \
    "$(orch_eval "SCRIPTS_DIR='$WORK/stub-scripts'; ORCH_DRY_RUN=0; ORCH_FORCE_DOTFILES=0; orch_run_stage shell")" \
    "ARGV:"

check_eq "shell stage dispatch forwards --force-dotfiles" \
    "$(orch_eval "SCRIPTS_DIR='$WORK/stub-scripts'; ORCH_DRY_RUN=0; ORCH_FORCE_DOTFILES=1; orch_run_stage shell")" \
    "ARGV:--force-dotfiles"

check_eq "dev preview includes optional and lms flags" \
    "$(orch_eval 'ORCH_SELECTED[optional]=1; ORCH_SELECTED[lms]=1; orch_stage_command_preview dev')" \
    "scripts/fedora/03-dev.sh --optional --lms"

check_eq "repos preview selects spicetify over spotify" \
    "$(orch_eval 'ORCH_SELECTED[spicetify]=1; ORCH_SELECTED[spotify]=1; printf "%s|" "$(orch_stage_command_preview repos)"; ORCH_SELECTED[spicetify]=0; printf "%s" "$(orch_stage_command_preview repos)"')" \
    "scripts/fedora/01-repos-media.sh --spicetify|scripts/fedora/01-repos-media.sh --spotify"

check_eq "third-party and pentest previews pass --all" \
    "$(orch_eval 'printf "%s|%s" "$(orch_stage_command_preview third_party)" "$(orch_stage_command_preview pentest)"')" \
    "scripts/fedora/06-extra-apps.sh --all|scripts/fedora/08-pentest.sh --all"

check_contains "update detail documents upgrade+refresh" \
    "$(orch_eval 'ORCH_UPDATE_MODE=upgrade; orch_stage_detail update')" \
    "dnf -y upgrade --refresh"
check_contains "update detail documents metadata-only refresh" \
    "$(orch_eval 'ORCH_UPDATE_MODE=refresh; orch_stage_detail update')" \
    "dnf makecache --refresh"
check_contains "dotfiles detail mentions clean desktop and toggle bind" \
    "$(orch_eval 'orch_stage_detail dotfiles')" \
    "SUPER+SHIFT+B toggles"
check_contains "hyprland detail reflects login manager choice" \
    "$(orch_eval 'ORCH_DM_CHOICE=sddm; orch_stage_detail hyprland')" \
    "login manager: SDDM Wayland"
check_contains "update mode labels explain upgrade" \
    "$(orch_eval 'ORCH_UPDATE_MODE=upgrade; orch_update_mode_label')" \
    "dnf upgrade --refresh"
check_contains "update mode labels explain refresh" \
    "$(orch_eval 'ORCH_UPDATE_MODE=refresh; orch_update_mode_label')" \
    "dnf makecache --refresh"
check_contains "update mode labels explain skip" \
    "$(orch_eval 'ORCH_UPDATE_MODE=skip; orch_update_mode_label')" \
    "Skip updates"

# ---------------------------------------------------------------------------
section "orchestrator smart menu and prompts"
# ---------------------------------------------------------------------------

menu_dump='orch_build_smart_menu; printf "%d|%s|%s" "${#ORCH_MENU_ACTIONS[@]}" "$(IFS=,; printf "%s" "${ORCH_MENU_ACTIONS[*]}")" "$(printf "%s\n" "${ORCH_MENU_LABELS[@]}")"'

menu_both=$(orch_eval "DETECT_DESKTOP_MODE=both; DETECT_GNOME=1; DETECT_HYPRLAND=1; DETECT_DMS=1; $menu_dump")
check_contains "smart menu both: 5 entries with customize + verify" "$menu_both" "5|gnome,hyprland,both,customize,verify|"
check_contains "smart menu both: update labels mention detected desktops" "$menu_both" "Update both desktops (GNOME + Hyprland)"
check_contains "smart menu both: customize entry exists" "$menu_both" "Customize stages, extras, login manager & update mode"

menu_gnome=$(orch_eval "DETECT_DESKTOP_MODE=gnome; DETECT_GNOME=1; DETECT_HYPRLAND=0; DETECT_DMS=0; $menu_dump")
check_contains "smart menu gnome: 5 entries with context labels" "$menu_gnome" "5|gnome,hyprland,both,customize,verify|"
check_contains "smart menu gnome: offers adding Hyprland/DMS" "$menu_gnome" "Skip GNOME stages — set up / update Hyprland + DMS"

menu_hypr=$(orch_eval "DETECT_DESKTOP_MODE=hyprland; DETECT_GNOME=0; DETECT_HYPRLAND=1; DETECT_DMS=1; $menu_dump")
check_contains "smart menu hyprland: 5 entries with context labels" "$menu_hypr" "5|hyprland,gnome,both,customize,verify|"
check_contains "smart menu hyprland: offers adding GNOME" "$menu_hypr" "Skip Hyprland — set up / update GNOME + apps"

menu_none=$(orch_eval "DETECT_DESKTOP_MODE=none; DETECT_GNOME=0; DETECT_HYPRLAND=0; DETECT_DMS=0; $menu_dump")
check_contains "smart menu none: 4 entries and no verify entry" "$menu_none" "4|both,gnome,hyprland,customize|"
check_contains "smart menu none: full setup label" "$menu_none" "Full setup: GNOME + Hyprland"

smart_menu_text=$(orch_eval "DETECT_DESKTOP_MODE=both; DETECT_GNOME=1; DETECT_HYPRLAND=1; orch_build_smart_menu; orch_print_smart_menu")
check_contains "print_smart_menu numbers the first entry" "$smart_menu_text" "1) Update GNOME + apps"
check_contains "print_smart_menu includes quit" "$smart_menu_text" "q) Quit"

# Update mode prompt choices.
for choice_mapping in "1:upgrade" "2:refresh" "3:skip"; do
    choice=${choice_mapping%%:*}
    want=${choice_mapping#*:}
    got=$(printf '%s\n' "$choice" | orch_eval 'ORCH_INTERACTIVE=1; ORCH_AUTO_YES=0; ORCH_UPDATE_MODE_ASK=1; orch_ensure_update_mode >/dev/null; printf "%s|%s" "$ORCH_UPDATE_MODE" "$ORCH_UPDATE_MODE_ASK"')
    check_eq "interactive update prompt choice $choice -> $want" "$got" "$want|0"
done

check_eq "interactive update prompt retries invalid input" \
    "$(printf 'x\n2\n' | orch_eval 'ORCH_INTERACTIVE=1; ORCH_AUTO_YES=0; ORCH_UPDATE_MODE_ASK=1; orch_ensure_update_mode >/dev/null 2>&1; printf "%s" "$ORCH_UPDATE_MODE"')" \
    "refresh"

check_eq "non-interactive run defaults to upgrade without prompting" \
    "$(orch_eval 'ORCH_INTERACTIVE=0; ORCH_AUTO_YES=0; ORCH_UPDATE_MODE_ASK=1; ORCH_UPDATE_MODE=upgrade; orch_ensure_update_mode </dev/null; printf "%s|%s" "$ORCH_UPDATE_MODE" "$ORCH_UPDATE_MODE_ASK"')" \
    "upgrade|0"

check_eq "pinned update mode is never asked" \
    "$(printf '' | orch_eval 'ORCH_INTERACTIVE=1; ORCH_AUTO_YES=0; ORCH_UPDATE_MODE_ASK=0; ORCH_UPDATE_MODE=skip; orch_ensure_update_mode; printf "%s" "$ORCH_UPDATE_MODE"')" \
    "skip"

check_eq "customize loop toggles stages and updates settings" \
    "$(printf '7\n1\n2\n3\n0\n' | orch_eval 'DETECT_DESKTOP_MODE=hyprland; DETECT_GNOME=0; DETECT_HYPRLAND=1; ORCH_DM_CHOICE=greetd; ORCH_UPDATE_MODE=upgrade; ORCH_UPDATE_MODE_ASK=1; ORCH_FORCE_DOTFILES=0; orch_apply_preset_hyprland; orch_customize_loop >/dev/null; printf "%s|%s|%s|%s|%s|%s" "${ORCH_SELECTED[apps]}" "${ORCH_SELECTED[flatpak]}" "$ORCH_UPDATE_MODE" "$ORCH_DM_CHOICE" "$ORCH_FORCE_DOTFILES" "$ORCH_UPDATE_MODE_ASK"')" \
    "1|1|refresh|sddm|1|0"

check_eq "customize loop cancel returns 1" \
    "$(printf 'q\n' | orch_eval 'if orch_customize_loop >/dev/null 2>&1; then printf "0"; else printf "1"; fi')" \
    "1"

check_eq "plan confirm cancel customize keeps plan and supports quit" \
    "$(printf 'c\nq\nq\n' | orch_eval 'ORCH_INTERACTIVE=1; ORCH_AUTO_YES=0; ORCH_DRY_RUN=0; ORCH_DM_CHOICE=greetd; ORCH_UPDATE_MODE=upgrade; orch_apply_preset_hyprland; orch_build_plan; if orch_confirm_plan_actions >/dev/null 2>&1; then printf "accepted"; else printf "quit"; fi')" \
    "quit"

confirm_result() {
    local input=$1 default=$2
    printf '%s' "$input" | orch_eval "ORCH_AUTO_YES=0; ORCH_INTERACTIVE=1; if orch_confirm_yes_no 'Proceed?' '$default' >/dev/null 2>&1; then printf 'yes'; else printf 'no'; fi"
}

check_eq "confirm helper: empty line uses default yes" \
    "$(confirm_result $'\n' yes)" "yes"
check_eq "confirm helper: empty line uses default no" \
    "$(confirm_result $'\n' no)" "no"
check_eq "confirm helper: EOF uses default yes" \
    "$(confirm_result '' yes)" "yes"
check_eq "confirm helper: EOF uses default no" \
    "$(confirm_result '' no)" "no"
check_eq "confirm helper: explicit y overrides default no" \
    "$(confirm_result $'y\n' no)" "yes"
check_eq "confirm helper: explicit yes overrides default no" \
    "$(confirm_result $'yes\n' no)" "yes"
check_eq "confirm helper: explicit n declines default yes" \
    "$(confirm_result $'n\n' yes)" "no"
check_eq "confirm helper: explicit NO declines default yes" \
    "$(confirm_result $'NO\n' yes)" "no"
check_eq "confirm helper: invalid input declines default yes" \
    "$(confirm_result $'maybe\n' yes)" "no"
check_eq "confirm helper: invalid input declines default no" \
    "$(confirm_result $'maybe\n' no)" "no"
check_eq "confirm helper: whitespace and case are normalized" \
    "$(confirm_result $'  YeS  \n' no)" "yes"
check_eq "confirm helper: auto-yes bypasses prompts" \
    "$(printf '%s' '' | orch_eval "ORCH_AUTO_YES=1; if orch_confirm_yes_no 'Proceed?' no >/dev/null 2>&1; then printf 'yes'; else printf 'no'; fi")" \
    "yes"

# ---------------------------------------------------------------------------
section "orchestrator interactive flow and executor"
# ---------------------------------------------------------------------------

flow=$(printf '2\n2\n' | orch_eval '
    ORCH_INTERACTIVE=1; ORCH_AUTO_YES=0; ORCH_DRY_RUN=1; ORCH_UPDATE_MODE_ASK=1
    TARGET_USER=tester
    DETECT_DESKTOP_MODE=both; DETECT_GNOME=1; DETECT_HYPRLAND=1; DETECT_DMS=1
    orch_ensure_update_mode >/dev/null
    orch_smart_choose >/dev/null
    printf "%s|%s" "$ORCH_UPDATE_MODE" "${ORCH_PLAN[*]}"
')
check_eq "interactive flow: update choice + dynamic menu builds the plan" "$flow" \
    "refresh|update repos shell hyprland dotfiles verify_hyprland"

flow_cancel=$(printf 'q\n' | orch_eval '
    ORCH_INTERACTIVE=1; ORCH_AUTO_YES=0; ORCH_DRY_RUN=0; ORCH_UPDATE_MODE_ASK=0
    DETECT_DESKTOP_MODE=both; DETECT_GNOME=1; DETECT_HYPRLAND=1; DETECT_DMS=1
    if orch_smart_choose >/dev/null 2>&1; then printf "chosen"; else printf "cancelled"; fi
')
check_eq "interactive flow: q cancels from smart menu" "$flow_cancel" "cancelled"

exec_out=$(printf 's\ny\nq\n' | orch_eval '
    ORCH_INTERACTIVE=1; ORCH_AUTO_YES=0; ORCH_DRY_RUN=0
    ORCH_PLAN=(repos apps shell)
    ORCH_SELECTED[repos]=1; ORCH_SELECTED[apps]=1; ORCH_SELECTED[shell]=1
    orch_run_stage() { printf "STAGE:%s\n" "$1"; }
    orch_execute_plan
    printf "RESULT:%s|%s|%s\n" "${ORCH_RAN[*]}" "${ORCH_SKIPPED[*]}" "${ORCH_FAILED_STAGE:-}"
')
check_contains "executor runs, skips, and quits per stage" "$exec_out" "STAGE:apps"
check_contains "executor summary records ran and skipped stages" "$exec_out" "RESULT:apps|repos shell|"
check_not_contains "executor quit stops before the next stage" "$exec_out" "STAGE:shell"

exec_quit_first=$(printf 'q\n' | orch_eval '
    ORCH_INTERACTIVE=1; ORCH_AUTO_YES=0; ORCH_DRY_RUN=0
    ORCH_PLAN=(repos apps shell)
    ORCH_SELECTED[repos]=1; ORCH_SELECTED[apps]=1; ORCH_SELECTED[shell]=1
    orch_run_stage() { printf "STAGE:%s\n" "$1"; }
    orch_execute_plan
    printf "RESULT:%s|%s\n" "${ORCH_RAN[*]}" "${ORCH_SKIPPED[*]}"
')
check_contains "executor quit on first stage marks all remaining stages skipped" \
    "$exec_quit_first" "RESULT:|repos apps shell"
check_not_contains "executor quit on first stage runs nothing" "$exec_quit_first" "STAGE:"

exec_quit_middle=$(printf 'y\nq\n' | orch_eval '
    ORCH_INTERACTIVE=1; ORCH_AUTO_YES=0; ORCH_DRY_RUN=0
    ORCH_PLAN=(repos apps shell)
    ORCH_SELECTED[repos]=1; ORCH_SELECTED[apps]=1; ORCH_SELECTED[shell]=1
    orch_run_stage() { printf "STAGE:%s\n" "$1"; }
    orch_execute_plan
    printf "RESULT:%s|%s\n" "${ORCH_RAN[*]}" "${ORCH_SKIPPED[*]}"
')
check_contains "executor quit mid-plan marks current and later stages skipped" \
    "$exec_quit_middle" "RESULT:repos|apps shell"
check_not_contains "executor quit mid-plan stops before later stage" \
    "$exec_quit_middle" "STAGE:shell"

fail_out=$(printf 'y\n' | orch_eval '
    ORCH_INTERACTIVE=1; ORCH_AUTO_YES=0; ORCH_DRY_RUN=0
    ORCH_PLAN=(repos apps)
    ORCH_SELECTED[repos]=1; ORCH_SELECTED[apps]=1
    orch_run_stage() { [[ $1 == repos ]] && return 1; return 0; }
    if orch_execute_plan; then printf "RESULT:ok"; else printf "RESULT:failed:%s" "$ORCH_FAILED_STAGE"; fi
' 2>&1 || true)
check_contains "executor stops on failure and reports the failed stage" "$fail_out" "RESULT:failed:repos"

dry_out=$(orch_eval '
    ORCH_INTERACTIVE=0; ORCH_AUTO_YES=0; ORCH_DRY_RUN=1
    ORCH_PLAN=(repos verify_hyprland)
    ORCH_SELECTED[repos]=1; ORCH_SELECTED[verify_hyprland]=1
    orch_run_stage() { printf "STAGE:%s\n" "$1"; }
    orch_execute_plan
    printf "RESULT:%s|%s\n" "${ORCH_RAN[*]}" "${ORCH_SKIPPED[*]}"
')
check_contains "dry-run skips verification stages instead of running them" "$dry_out" "RESULT:repos|verify_hyprland"
check_not_contains "dry-run does not execute verification" "$dry_out" "STAGE:verify_hyprland"

# ---------------------------------------------------------------------------
section "installer CLI help and non-interactive guard"
# ---------------------------------------------------------------------------

fedora_help=$(bash "$REPO_ROOT/scripts/install-fedora.sh" --help)
for flag in --gnome --hyprland --both --update --refresh-only --no-update \
    --nvidia --greetd --sddm --no-greeter --dotfiles --no-dotfiles \
    --force-dotfiles --optional --lms --flatpak --third-party --spotify \
    --spicetify --pentest --appearance --vencord --local-apps --yes --dry-run; do
    check_contains "install-fedora.sh --help documents $flag" "$fedora_help" "$flag"
done
check_contains "install-fedora.sh help describes update upgrade" "$fedora_help" "dnf upgrade --refresh"
check_contains "install-fedora.sh help describes refresh-only" "$fedora_help" "dnf makecache --refresh"

hypr_help=$(bash "$REPO_ROOT/scripts/install-hyprland.sh" --help)
for flag in --dry-run --nvidia --greetd --sddm --no-greeter --dotfiles \
    --no-dotfiles --force-dotfiles --update --refresh-only --no-update --yes; do
    check_contains "install-hyprland.sh --help documents $flag" "$hypr_help" "$flag"
done
check_contains "install-hyprland.sh help says GNOME is optional" "$hypr_help" "GNOME is optional"
check_contains "install-hyprland.sh help includes shared repos/shell stages" "$hypr_help" "shared repos/shell stages"

fedora_guard=$(bash "$REPO_ROOT/scripts/install-fedora.sh" </dev/null 2>&1 || true)
check_contains "install-fedora.sh refuses non-interactive runs without flags" "$fedora_guard" "Non-interactive input detected"
check_contains "install-fedora.sh guard suggests --yes" "$fedora_guard" "--yes"

hypr_guard=$(bash "$REPO_ROOT/scripts/install-hyprland.sh" </dev/null 2>&1 || true)
check_contains "install-hyprland.sh refuses non-interactive runs without flags" "$hypr_guard" "Non-interactive input detected"
check_contains "install-hyprland.sh guard suggests --yes" "$hypr_guard" "--yes"

# ---------------------------------------------------------------------------
section "dashboard dynamic Fedora menu"
# ---------------------------------------------------------------------------

dashboard_menu() {
    local rpmdb=$1 apps=$2 flatpak=$3 home=$4 wayland=$5 xsessions=$6 units=$7 link=$8
    local cmd=$DETECT_ROOT/cmd-empty
    [[ $rpmdb == *both* || $rpmdb == *gnome* ]] && cmd=$DETECT_ROOT/cmd-common
    FEDORA_DETECT_RPM_DB="$rpmdb" \
    FEDORA_APPLICATIONS_DIR="$apps" \
    FEDORA_FLATPAK_APPLICATIONS_DIR="$flatpak" \
    FEDORA_DETECT_HOME="$home" \
    FEDORA_WAYLAND_SESSION_DIR="$wayland" \
    FEDORA_XSESSION_DIR="$xsessions" \
    FEDORA_SYSTEMD_UNIT_DIR="$units" \
    FEDORA_DISPLAY_MANAGER_LINK="$link" \
    FEDORA_DETECT_CMD_DIR="$cmd" \
    bash -c '
        set -euo pipefail
        source "$1/lib/dashboard/config.sh"
        source "$1/lib/dashboard/scan.sh"
        TARGET_HOME=$2
        scan_fedora_desktops
        build_fedora_main_menu
        printf "%s|%s|%s|%s|%s|%s" "$DETECT_DESKTOP_MODE" "${#DASH_MENU_LABELS[@]}" "$(IFS=,; printf "%s" "${DASH_MENU_ACTIONS[*]}")" "${DASH_MENU_LABELS[3]}" "${DASH_MENU_LABELS[4]}" "${DASH_MENU_LABELS[6]}"
    ' _ "$REPO_ROOT" "$home"
}

dash_both=$(dashboard_menu "$DETECT_ROOT/rpmdb-both" "$DETECT_ROOT/apps" \
    "$DETECT_ROOT/flatpak-apps" "$DETECT_ROOT/home" \
    "$DETECT_ROOT/wayland-empty" "$DETECT_ROOT/xsessions-empty" \
    "$DETECT_ROOT/units" "$DETECT_ROOT/link-gdm")
check_contains "dashboard menu both: 9 entries with desktop_setup action" "$dash_both" \
    "both|9|checks,logs,system_update,desktop_setup,pentest,harden_ssh,remote_vps,refresh,exit|"
check_contains "dashboard menu both: dynamic desktop label" "$dash_both" \
    "Fedora desktops (GNOME + Hyprland/DMS)|Both detected"
check_contains "dashboard menu both: desktop description mentions guided setup" "$dash_both" \
    "guided smart setup/update"

dash_hypr=$(dashboard_menu "$DETECT_ROOT/rpmdb-hypr" "$DETECT_ROOT/apps-empty" \
    "$DETECT_ROOT/flatpak-empty" "$DETECT_ROOT/home-empty" \
    "$DETECT_ROOT/wayland-empty" "$DETECT_ROOT/xsessions-empty" \
    "$DETECT_ROOT/units" "$DETECT_ROOT/link-greetd")
check_contains "dashboard menu hyprland: dynamic desktop label" "$dash_hypr" \
    "Fedora desktop (Hyprland / DMS)|Hyprland/DMS detected"

dash_gnome=$(dashboard_menu "$DETECT_ROOT/rpmdb-gnome" "$DETECT_ROOT/apps-empty" \
    "$DETECT_ROOT/flatpak-empty" "$DETECT_ROOT/home-empty" \
    "$DETECT_ROOT/wayland-empty" "$DETECT_ROOT/xsessions-empty" \
    "$DETECT_ROOT/units-empty" "$DETECT_ROOT/link-sddm")
check_contains "dashboard menu gnome: dynamic desktop label" "$dash_gnome" \
    "Fedora desktop (GNOME)|GNOME detected"

dash_none=$(dashboard_menu "$DETECT_ROOT/rpmdb-empty" "$DETECT_ROOT/apps-empty" \
    "$DETECT_ROOT/flatpak-empty" "$DETECT_ROOT/home-empty" \
    "$DETECT_ROOT/wayland-empty" "$DETECT_ROOT/xsessions-empty" \
    "$DETECT_ROOT/units-empty" "$DETECT_ROOT/link-missing")
check_contains "dashboard menu none: generic desktop label" "$dash_none" \
    "Fedora desktop setup|No desktop detected"

# ---------------------------------------------------------------------------
section "Hyprland DMS autostart"
# ---------------------------------------------------------------------------

check_eq "Hyprland autostart does not launch playerctld (avoids duplicate media cards)" \
    "$(grep -cE '^[[:space:]]*hl\.exec_cmd\([^)]*playerctld' "$REPO_ROOT/dotfiles/hypr/autostart.lua" || true)" \
    "0"

# ---------------------------------------------------------------------------
section "desktop overlay toggle (clean / normal)"
# ---------------------------------------------------------------------------

desktop_script="$REPO_ROOT/dotfiles/hypr/scripts/desktop-mode.sh"
settings="$WORK/dms/settings.json"
mkdir -p "$(dirname "$settings")"
cat > "$settings" <<'EOF'
{
  "barConfigs": [{"id": "default", "enabled": true, "visible": true, "autoHide": true}],
  "dockConfigs": [{"id": "dock", "enabled": true}],
  "screenCornersEnabled": true,
  "screenCornersOverFullscreen": true,
  "hyprlandLayoutGapsOverride": 4,
  "hyprlandLayoutGapsOutOverride": 4,
  "hyprlandLayoutBorderSize": 2,
  "hyprlandLayoutRadiusOverride": 5
}
EOF

settings_field() {
    python3 - "$settings" "$1" <<'PY'
import json
import sys

data = json.load(open(sys.argv[1], encoding="utf-8"))
expr = sys.argv[2]
bar = data["barConfigs"][0]
dock = data["dockConfigs"][0]
env = {
    "bar_enabled": bar.get("enabled"),
    "bar_visible": bar.get("visible"),
    "bar_autohide": bar.get("autoHide"),
    "dock_enabled": dock.get("enabled"),
    "corners": data.get("screenCornersEnabled"),
    "corners_full": data.get("screenCornersOverFullscreen"),
    "gaps": data.get("hyprlandLayoutGapsOverride"),
    "gaps_out": data.get("hyprlandLayoutGapsOutOverride"),
    "border": data.get("hyprlandLayoutBorderSize"),
    "radius": data.get("hyprlandLayoutRadiusOverride"),
}
print("|".join(str(env[name]) for name in expr.split(",")))
PY
}

status_out=$(DMS_SETTINGS_FILE="$settings" bash "$desktop_script" status)
check_contains "desktop-mode status reports normal before toggle" "$status_out" "mode=normal bar=visible dock=visible corners=on"

toggle_out=$(DMS_SETTINGS_FILE="$settings" bash "$desktop_script" toggle)
check_contains "desktop-mode toggle switches to clean" "$toggle_out" "clean applied"
check_eq "clean hides bar, dock, and corners; borderless zero layout" \
    "$(settings_field 'bar_enabled,bar_visible,bar_autohide,dock_enabled,corners,corners_full,gaps,gaps_out,border,radius')" \
    "False|False|False|False|False|False|0|0|0|0"
check_eq "clean mode reports hidden overlays" \
    "$(DMS_SETTINGS_FILE="$settings" bash "$desktop_script" status)" \
    "mode=clean bar=hidden dock=hidden corners=off settings=$settings"

toggle_back=$(DMS_SETTINGS_FILE="$settings" bash "$desktop_script" toggle)
check_contains "desktop-mode toggle switches back to normal" "$toggle_back" "normal applied"
check_eq "normal restores bar/dock/corners while keeping borderless layout" \
    "$(settings_field 'bar_enabled,bar_visible,bar_autohide,dock_enabled,corners,corners_full,gaps,gaps_out,border,radius')" \
    "True|True|False|True|True|False|0|0|0|0"

check_eq "desktop-mode rejects unknown modes" \
    "$(DMS_SETTINGS_FILE="$settings" bash "$desktop_script" bogus >/dev/null 2>&1; printf '%s' "$?")" \
    "1"

# ---------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
(( TESTS_FAILED == 0 ))
