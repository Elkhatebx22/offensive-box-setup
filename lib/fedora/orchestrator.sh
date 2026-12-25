#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/orchestrator.sh — smart Fedora setup planner & executor.
#  Shared by scripts/install-fedora.sh and scripts/install-hyprland.sh.
#
#  Design goals:
#    * Detect what is installed (GNOME / Hyprland / DMS / launchers).
#    * Offer a short, dynamic main menu; detailed choices live in Customize.
#    * Show every stage's description and exact command before running.
#    * Ask before each stage (unless --yes / non-interactive / --dry-run).
#    * Keep GNOME and Hyprland/DMS stages independent.
#    * Ask about upgrading repos/packages before any installation.
# =============================================================================
# shellcheck shell=bash
# shellcheck disable=SC2034  # ORCH_* globals are consumed by callers/tests

# Feature flags (set by the installer from CLI options before presets run).
ORCH_OPT_OPTIONAL=0
ORCH_OPT_LMS=0
ORCH_OPT_FLATPAK=0
ORCH_OPT_THIRD_PARTY=0
ORCH_OPT_SPOTIFY=0
ORCH_OPT_SPICETIFY=0
ORCH_OPT_PENTEST=0
ORCH_OPT_APPEARANCE=0
ORCH_OPT_VENCORD=0
ORCH_OPT_LOCAL_APPS=0
ORCH_OPT_NVIDIA=0
ORCH_DOTFILES_DEFAULT=1
ORCH_FORCE_DOTFILES=0

# Runtime state.
ORCH_DRY_RUN="${DRY_RUN:-0}"
ORCH_AUTO_YES=0
ORCH_INTERACTIVE=0
ORCH_UPDATE_MODE="upgrade"      # upgrade | refresh | skip
ORCH_UPDATE_MODE_ASK=1          # ask interactively unless CLI pinned it
ORCH_DM_CHOICE="greetd"         # greetd | sddm | none

declare -A ORCH_SELECTED=()
declare -a ORCH_STAGE_ORDER=(
    repos third_party apps vencord dev kvm system shell pentest appearance
    clipboard memory local_apps nvidia hyprland dotfiles verify_gnome
    verify_hyprland
)
declare -a ORCH_TOGGLE_ORDER=(
    repos third_party apps flatpak vencord dev optional lms kvm system shell
    pentest appearance clipboard memory local_apps spotify spicetify nvidia
    hyprland dotfiles verify_gnome verify_hyprland
)
declare -a ORCH_PLAN=()
declare -a ORCH_RAN=()
declare -a ORCH_SKIPPED=()
declare -a ORCH_MENU_LABELS=()
declare -a ORCH_MENU_ACTIONS=()

# ---------------------------------------------------------------------------
# Stage metadata
# ---------------------------------------------------------------------------

orch_stage_title() {
    case $1 in
        update)          printf 'System update / repository refresh' ;;
        repos)           printf 'RPM Fusion + media codecs' ;;
        third_party)     printf 'Third-party apps (Tailscale / VS Code)' ;;
        apps)            printf 'Apps + fonts' ;;
        vencord)         printf 'Vencord (Discord client mod)' ;;
        dev)             printf 'Development toolchain' ;;
        kvm)             printf 'KVM / libvirt' ;;
        system)          printf 'System utilities + services' ;;
        shell)           printf 'Zsh + kitty terminal' ;;
        pentest)         printf 'Security / pentest tools' ;;
        appearance)      printf 'GNOME appearance' ;;
        clipboard)       printf 'Clipboard history (GPaste)' ;;
        memory)          printf 'Memory protection + swap fallback' ;;
        local_apps)      printf 'Pinned local / third-party apps' ;;
        nvidia)          printf 'NVIDIA proprietary driver' ;;
        hyprland)        printf 'Hyprland + DMS stack + login manager' ;;
        dotfiles)        printf 'Hyprland dotfiles + clean desktop' ;;
        verify_gnome)    printf 'Verify GNOME desktop setup' ;;
        verify_hyprland) printf 'Verify Hyprland / DMS setup' ;;
        *)               printf '%s' "$1" ;;
    esac
}

_orch_read_section() {
    # _orch_read_section <manifest> <section> — shared manifest parser with a
    # small fallback so this lib can be sourced without lib/fedora/common.sh.
    local file=$1 section=$2
    if declare -F read_pkg_section >/dev/null 2>&1; then
        read_pkg_section "$file" "$section"
        return 0
    fi
    [[ -f $file ]] || return 0
    awk -v want="[$section]" '
        { line=$0; sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line) }
        line == "" || line ~ /^#/ { next }
        line ~ /^\[[^]]+\]$/ { in_section = (line == want); next }
        in_section { print line }
    ' "$file"
}

_orch_section_counts() {
    # _orch_section_counts <manifest> <section> — "N packages (M missing)"
    local file=$1 section=$2
    local -a pkgs=()
    local total missing=0 p
    if [[ -n $file && -f $file ]]; then
        mapfile -t pkgs < <(_orch_read_section "$file" "$section" 2>/dev/null || true)
    fi
    total=${#pkgs[@]}
    if (( total == 0 )); then
        printf '0 packages'
        return 0
    fi
    if declare -F pkg_installed >/dev/null 2>&1; then
        for p in "${pkgs[@]}"; do
            pkg_installed "$p" || missing=$((missing + 1))
        done
    else
        missing=$total
    fi
    if (( missing == 0 )); then
        printf '%d packages (all installed)' "$total"
    elif (( missing == total )); then
        printf '%d packages' "$total"
    else
        printf '%d packages (%d missing)' "$total" "$missing"
    fi
}

orch_update_mode_label() {
    case $ORCH_UPDATE_MODE in
        refresh) printf 'Refresh repo metadata only (dnf makecache --refresh)' ;;
        skip)    printf 'Skip updates before installing' ;;
        *)       printf 'Upgrade installed packages + refresh repos (dnf upgrade --refresh)' ;;
    esac
}

orch_dm_label() {
    case $ORCH_DM_CHOICE in
        sddm)    printf 'SDDM Wayland' ;;
        none)    printf 'keep current display manager (no greeter config)' ;;
        *)       printf 'greetd + DMS greeter (default)' ;;
    esac
}

orch_stage_detail() {
    local id=$1
    local manifest="${USER_APPS_DOC:-}"
    local detail=""
    case $id in
        update)
            if [[ $ORCH_UPDATE_MODE == refresh ]]; then
                detail='Refresh repository metadata only (`dnf makecache --refresh`); no package upgrades.'
            else
                detail='Refresh repo metadata and upgrade installed Fedora packages (`dnf -y upgrade --refresh`).'
            fi
            ;;
        repos)
            detail="Enable RPM Fusion free/nonfree/tainted + OpenH264; install media stack [media] ($(_orch_section_counts "$manifest" media))."
            if (( ${ORCH_SELECTED[spicetify]:-0} )); then
                detail+=" Also Spotify + Spicetify CLI/Marketplace."
            elif (( ${ORCH_SELECTED[spotify]:-0} )); then
                detail+=" Also Spotify Flatpak."
            fi
            ;;
        third_party)
            detail='Install opt-in third-party RPMs (Tailscale, VS Code) via 06-extra-apps.sh --all.'
            ;;
        apps)
            detail="Install desktop apps [rpm] ($(_orch_section_counts "$manifest" rpm)) and fonts [fonts] ($(_orch_section_counts "$manifest" fonts))."
            if (( ${ORCH_SELECTED[flatpak]:-0} )); then
                detail+=" Also optional Flatpak apps [flatpak] ($(_orch_section_counts "$manifest" flatpak))."
            fi
            ;;
        vencord)
            detail='Install the pinned Vencord Installer CLI, patch Discord, and apply the curated plugin preset.'
            ;;
        dev)
            detail="Install core dev toolchain [dev] ($(_orch_section_counts "$manifest" dev))."
            if (( ${ORCH_SELECTED[optional]:-0} )); then
                detail+=" Also [dev-optional] ($(_orch_section_counts "$manifest" dev-optional))."
            fi
            if (( ${ORCH_SELECTED[lms]:-0} )); then
                detail+=" Also [dev-lms] ($(_orch_section_counts "$manifest" dev-lms))."
            fi
            ;;
        kvm)
            detail="Install KVM/libvirt/QEMU/virt-manager [kvm] ($(_orch_section_counts "$manifest" kvm))."
            ;;
        system)
            detail="Install system/network/storage utilities + baseline services [system] ($(_orch_section_counts "$manifest" system))."
            ;;
        shell)
            detail="Install zsh + autosuggestions + kitty nightly (Arabic bidi) + shell/kitty dotfiles [shell] ($(_orch_section_counts "$manifest" shell))."
            ;;
        pentest)
            detail='Install the full security / web pentest toolchain via 08-pentest.sh --all (RPMs, user-local tools, wordlists, Burp Suite, Caido).'
            ;;
        appearance)
            detail='Apply the saved GNOME desktop look via 09-gnome-appearance.sh (dock, blur, theme, icons, cursor, wallpaper) — GNOME only.'
            ;;
        clipboard)
            detail='Install GPaste clipboard history + GNOME extension (Super+V) — GNOME only.'
            ;;
        memory)
            detail='Configure uresourced MemoryLow protection + 8 GiB Btrfs swapfile fallback.'
            ;;
        local_apps)
            detail='Install pinned local/third-party apps from manifests/fedora-local-apps.ini (Antigravity, GTK4 Theme Switcher, T3 Code, Codex, Pi).'
            ;;
        nvidia)
            detail='Install the NVIDIA proprietary driver (auto branch: 620/580, refused for Kepler/470xx).'
            ;;
        hyprland)
            detail="Enable Hyprland/DMS COPRs; install [hyprland] ($(_orch_section_counts "$manifest" hyprland)) + [hyprland-login] ($(_orch_section_counts "$manifest" hyprland-login)); login manager: $(orch_dm_label)."
            ;;
        dotfiles)
            detail="Install Hyprland / Dux Files / Thunar dotfiles for ${TARGET_USER:-the desktop user}, set the DMS wallpaper, and apply clean desktop defaults (bar/dock/corners hidden; SUPER+SHIFT+B toggles)."
            ;;
        verify_gnome)
            detail='Run the GNOME desktop verification report (99-verify.sh).'
            ;;
        verify_hyprland)
            detail='Run the Hyprland / DMS verification report (verify-hyprland.sh).'
            ;;
        *)
            detail="Run stage: $id"
            ;;
    esac
    printf '%s' "$detail"
}

_orch_with_dry_run() {
    local out=$1
    if (( ORCH_DRY_RUN )); then
        out+=" --dry-run"
    fi
    printf '%s' "$out"
}

orch_stage_command_preview() {
    local id=$1
    local cmd=""
    case $id in
        update)
            if [[ $ORCH_UPDATE_MODE == refresh ]]; then
                cmd='scripts/fedora/00-system-update.sh --refresh-only'
            else
                cmd='scripts/fedora/00-system-update.sh'
            fi
            ;;
        repos)
            cmd='scripts/fedora/01-repos-media.sh'
            if (( ${ORCH_SELECTED[spicetify]:-0} )); then
                cmd+=' --spicetify'
            elif (( ${ORCH_SELECTED[spotify]:-0} )); then
                cmd+=' --spotify'
            fi
            ;;
        third_party)
            cmd='scripts/fedora/06-extra-apps.sh --all'
            ;;
        apps)
            cmd='scripts/fedora/02-apps-fonts.sh'
            if (( ${ORCH_SELECTED[flatpak]:-0} )); then cmd+=' --flatpak'; fi
            ;;
        vencord)
            cmd='scripts/fedora/13-vencord.sh'
            ;;
        dev)
            cmd='scripts/fedora/03-dev.sh'
            if (( ${ORCH_SELECTED[optional]:-0} )); then cmd+=' --optional'; fi
            if (( ${ORCH_SELECTED[lms]:-0} )); then cmd+=' --lms'; fi
            ;;
        kvm)    cmd='scripts/fedora/04-kvm.sh' ;;
        system) cmd='scripts/fedora/05-system.sh' ;;
        shell)
            cmd='scripts/fedora/10-zsh.sh'
            if (( ORCH_FORCE_DOTFILES )); then cmd+=' --force-dotfiles'; fi
            ;;
        pentest) cmd='scripts/fedora/08-pentest.sh --all' ;;
        appearance) cmd='scripts/fedora/09-gnome-appearance.sh' ;;
        clipboard) cmd='scripts/fedora/11-clipboard.sh' ;;
        memory) cmd='scripts/fedora/12-memory.sh' ;;
        local_apps) cmd='scripts/fedora/14-local-apps.sh' ;;
        nvidia) cmd='scripts/fedora/nvidia-driver.sh --branch auto' ;;
        hyprland)
            cmd='scripts/fedora/hyprland-dms.sh'
            case $ORCH_DM_CHOICE in
                sddm) cmd+=' --sddm' ;;
                none) cmd+=' --no-greeter' ;;
                *)    cmd+=' --greetd' ;;
            esac
            ;;
        dotfiles)
            cmd='scripts/fedora/dotfiles.sh'
            if (( ORCH_DRY_RUN )); then cmd+=' --dry-run'; fi
            if (( ORCH_FORCE_DOTFILES )); then cmd+=' --force-dotfiles'; fi
            if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
                cmd+=" (as ${TARGET_USER:-desktop user}, no sudo)"
            else
                cmd+=' (as your normal user, no sudo)'
            fi
            ;;
        verify_gnome)    cmd='scripts/fedora/99-verify.sh' ;;
        verify_hyprland) cmd='scripts/fedora/verify-hyprland.sh' ;;
        *)               cmd="$id" ;;
    esac
    if [[ $id != dotfiles ]]; then
        cmd=$(_orch_with_dry_run "$cmd")
    fi
    printf '%s' "$cmd"
}

# ---------------------------------------------------------------------------
# Selection presets and toggles
# ---------------------------------------------------------------------------

orch_reset_selection() {
    local id
    for id in "${ORCH_TOGGLE_ORDER[@]}"; do
        ORCH_SELECTED[$id]=0
    done
}

orch_apply_extra_flags() {
    if (( ORCH_OPT_THIRD_PARTY )); then ORCH_SELECTED[third_party]=1; fi
    if (( ORCH_OPT_FLATPAK )); then
        ORCH_SELECTED[apps]=1
        ORCH_SELECTED[flatpak]=1
    fi
    if (( ORCH_OPT_VENCORD )); then
        ORCH_SELECTED[apps]=1
        ORCH_SELECTED[vencord]=1
    fi
    if (( ORCH_OPT_OPTIONAL )); then
        ORCH_SELECTED[dev]=1
        ORCH_SELECTED[optional]=1
    fi
    if (( ORCH_OPT_LMS )); then
        ORCH_SELECTED[dev]=1
        ORCH_SELECTED[lms]=1
    fi
    if (( ORCH_OPT_PENTEST )); then ORCH_SELECTED[pentest]=1; fi
    if (( ORCH_OPT_NVIDIA )); then ORCH_SELECTED[nvidia]=1; fi
    if (( ORCH_OPT_APPEARANCE )); then
        if (( ! ${ORCH_SELECTED[verify_gnome]:-0} )); then
            die "--appearance requires a GNOME desktop path (use --gnome or --both; it is not available for --hyprland only)."
            return 1
        fi
        ORCH_SELECTED[appearance]=1
    fi
    if (( ORCH_OPT_LOCAL_APPS )); then ORCH_SELECTED[local_apps]=1; fi
    if (( ORCH_OPT_SPICETIFY )); then
        ORCH_SELECTED[repos]=1
        ORCH_SELECTED[spicetify]=1
        ORCH_SELECTED[spotify]=0
    elif (( ORCH_OPT_SPOTIFY )); then
        ORCH_SELECTED[repos]=1
        ORCH_SELECTED[spotify]=1
    fi
}

orch_apply_preset_gnome() {
    local id
    orch_reset_selection
    for id in repos apps dev kvm system shell clipboard memory; do
        ORCH_SELECTED[$id]=1
    done
    ORCH_SELECTED[verify_gnome]=1
    orch_apply_extra_flags
}

orch_apply_preset_hyprland() {
    orch_reset_selection
    ORCH_SELECTED[repos]=1
    ORCH_SELECTED[shell]=1
    ORCH_SELECTED[hyprland]=1
    if (( ORCH_DOTFILES_DEFAULT )); then ORCH_SELECTED[dotfiles]=1; fi
    ORCH_SELECTED[verify_hyprland]=1
    orch_apply_extra_flags
}

orch_apply_preset_both() {
    orch_apply_preset_gnome
    ORCH_SELECTED[hyprland]=1
    if (( ORCH_DOTFILES_DEFAULT )); then ORCH_SELECTED[dotfiles]=1; fi
    ORCH_SELECTED[verify_hyprland]=1
    orch_apply_extra_flags
}

orch_apply_preset_verify() {
    orch_reset_selection
    if (( ${DETECT_GNOME:-0} )); then ORCH_SELECTED[verify_gnome]=1; fi
    if (( ${DETECT_HYPRLAND:-0} || ${DETECT_DMS:-0} )); then ORCH_SELECTED[verify_hyprland]=1; fi
    if (( ! ${ORCH_SELECTED[verify_gnome]:-0} && ! ${ORCH_SELECTED[verify_hyprland]:-0} )); then
        ORCH_SELECTED[verify_gnome]=1
    fi
    ORCH_UPDATE_MODE="skip"
    ORCH_UPDATE_MODE_ASK=0
}

orch_apply_preset_detected() {
    case ${DETECT_DESKTOP_MODE:-none} in
        gnome)    orch_apply_preset_gnome ;;
        hyprland) orch_apply_preset_hyprland ;;
        *)        orch_apply_preset_both ;;
    esac
}

_orch_any_selected() {
    local id
    for id in "${ORCH_TOGGLE_ORDER[@]}"; do
        (( ${ORCH_SELECTED[$id]:-0} )) && return 0
    done
    return 1
}

orch_default_mode_from_detection() {
    case ${DETECT_DESKTOP_MODE:-none} in
        both)     printf 'both' ;;
        hyprland) printf 'hyprland' ;;
        gnome)    printf 'gnome' ;;
        *)        printf 'both' ;;
    esac
}

orch_toggle_stage() {
    local id=$1 cur=0
    cur=${ORCH_SELECTED[$id]:-0}
    if (( cur )); then
        ORCH_SELECTED[$id]=0
        case $id in
            apps)
                ORCH_SELECTED[flatpak]=0
                ORCH_SELECTED[vencord]=0
                ;;
            dev)
                ORCH_SELECTED[optional]=0
                ORCH_SELECTED[lms]=0
                ;;
            repos)
                ORCH_SELECTED[spotify]=0
                ORCH_SELECTED[spicetify]=0
                ;;
        esac
    else
        ORCH_SELECTED[$id]=1
        case $id in
            flatpak|vencord) ORCH_SELECTED[apps]=1 ;;
            optional|lms) ORCH_SELECTED[dev]=1 ;;
            spotify)
                ORCH_SELECTED[repos]=1
                ORCH_SELECTED[spicetify]=0
                ;;
            spicetify)
                ORCH_SELECTED[repos]=1
                ORCH_SELECTED[spotify]=0
                ;;
            hyprland) ORCH_SELECTED[shell]=1 ;;
        esac
    fi
}

orch_toggle_label() {
    case $1 in
        repos)           printf 'Repos & media codecs (stage 01)' ;;
        third_party)     printf 'Third-party apps: Tailscale / VS Code (stage 06)' ;;
        apps)            printf 'Apps + fonts (stage 02)' ;;
        flatpak)         printf 'Optional Flatpak apps (needs Apps)' ;;
        vencord)         printf 'Vencord Discord mod (needs Apps)' ;;
        dev)             printf 'Development toolchain (stage 03)' ;;
        optional)        printf 'Dev optional: Java 25 + Maven (needs Dev)' ;;
        lms)             printf 'Dev LMS: MariaDB + Valkey (needs Dev)' ;;
        kvm)             printf 'KVM / libvirt (stage 04)' ;;
        system)          printf 'System utilities + services (stage 05)' ;;
        shell)           printf 'Zsh + kitty terminal (stage 10; needed by Hyprland)' ;;
        pentest)         printf 'Security / pentest tools (stage 08)' ;;
        appearance)      printf 'GNOME appearance (stage 09; GNOME only)' ;;
        clipboard)       printf 'GPaste clipboard (stage 11; GNOME only)' ;;
        memory)          printf 'Memory protection + swap (stage 12)' ;;
        local_apps)      printf 'Pinned local / third-party apps (stage 14)' ;;
        spotify)         printf 'Spotify Flatpak (run by stage 01)' ;;
        spicetify)       printf 'Spotify + Spicetify CLI/Marketplace (run by stage 01)' ;;
        nvidia)          printf 'NVIDIA proprietary driver (before Hyprland)' ;;
        hyprland)        printf 'Hyprland + DMS stack + login manager' ;;
        dotfiles)        printf 'Hyprland dotfiles + clean desktop (as user, no sudo)' ;;
        verify_gnome)    printf 'Verify GNOME setup (99-verify.sh)' ;;
        verify_hyprland) printf 'Verify Hyprland/DMS setup (verify-hyprland.sh)' ;;
        *)               printf '%s' "$1" ;;
    esac
}

orch_build_plan() {
    ORCH_PLAN=()
    if [[ $ORCH_UPDATE_MODE != skip ]]; then
        ORCH_PLAN+=(update)
    fi
    local id
    for id in "${ORCH_STAGE_ORDER[@]}"; do
        if (( ${ORCH_SELECTED[$id]:-0} )); then
            ORCH_PLAN+=("$id")
        fi
    done
}

orch_plan_has() {
    local want=$1 id
    for id in "${ORCH_PLAN[@]}"; do
        [[ $id == "$want" ]] && return 0
    done
    return 1
}

orch_plan_has_gnome_stages() {
    local id
    for id in "${ORCH_PLAN[@]}"; do
        case $id in
            apps|third_party|vencord|appearance|clipboard|verify_gnome) return 0 ;;
        esac
    done
    return 1
}

orch_plan_has_hyprland_stages() {
    orch_plan_has hyprland || orch_plan_has dotfiles || orch_plan_has verify_hyprland
}

# ---------------------------------------------------------------------------
# Prompts and interactive menus
# ---------------------------------------------------------------------------

orch_prompt_line() {
    # orch_prompt_line <prompt> [default] — reply on stdout; 1 on EOF.
    local prompt=$1 default=${2:-} reply=""
    if [[ -n $default ]]; then
        printf '%s [%s]: ' "$prompt" "$default" >&2
    else
        printf '%s: ' "$prompt" >&2
    fi
    if ! IFS= read -r reply; then
        printf '\n' >&2
        return 1
    fi
    reply=${reply#"${reply%%[![:space:]]*}"}
    reply=${reply%"${reply##*[![:space:]]}"}
    [[ -n $reply ]] || reply=$default
    printf '%s' "$reply"
}

orch_confirm_yes_no() {
    # orch_confirm_yes_no <prompt> [default: yes|no]
    local prompt=$1 default=${2:-yes} reply hint="Y/n"
    if (( ORCH_AUTO_YES )); then
        return 0
    fi
    [[ $default == no ]] && hint="y/N"
    printf '%s [%s]: ' "$prompt" "$hint" >&2
    if ! IFS= read -r reply; then
        printf '\n' >&2
        [[ $default == yes ]]
        return
    fi
    reply=${reply,,}
    reply=${reply//[[:space:]]/}
    case $reply in
        "") [[ $default == yes ]] ;;
        y|yes) return 0 ;;
        *) return 1 ;;
    esac
}

orch_ask_update_mode() {
    local choice
    printf '\nBefore installing anything, keep Fedora up to date?\n'
    printf '  1) Upgrade installed packages + refresh repos (dnf upgrade --refresh)  [default]\n'
    printf '  2) Refresh repo metadata only (dnf makecache --refresh)\n'
    printf '  3) Skip updates and continue\n'
    while true; do
        if ! choice=$(orch_prompt_line "Choose 1-3" "1"); then
            return 1
        fi
        case $choice in
            1) ORCH_UPDATE_MODE="upgrade"; break ;;
            2) ORCH_UPDATE_MODE="refresh"; break ;;
            3|s|skip) ORCH_UPDATE_MODE="skip"; break ;;
            *)
                printf 'Please enter 1, 2, or 3.\n' >&2
                ;;
        esac
    done
    ORCH_UPDATE_MODE_ASK=0
}

orch_build_smart_menu() {
    ORCH_MENU_LABELS=()
    ORCH_MENU_ACTIONS=()
    case ${DETECT_DESKTOP_MODE:-none} in
        both)
            ORCH_MENU_LABELS+=("Update GNOME + apps")
            ORCH_MENU_ACTIONS+=("gnome")
            ORCH_MENU_LABELS+=("Update Hyprland / DMS (skip GNOME stages)")
            ORCH_MENU_ACTIONS+=("hyprland")
            ORCH_MENU_LABELS+=("Update both desktops (GNOME + Hyprland)")
            ORCH_MENU_ACTIONS+=("both")
            ;;
        gnome)
            ORCH_MENU_LABELS+=("Update GNOME + apps")
            ORCH_MENU_ACTIONS+=("gnome")
            ORCH_MENU_LABELS+=("Skip GNOME stages — set up / update Hyprland + DMS")
            ORCH_MENU_ACTIONS+=("hyprland")
            ORCH_MENU_LABELS+=("Set up / update both (GNOME + Hyprland)")
            ORCH_MENU_ACTIONS+=("both")
            ;;
        hyprland)
            ORCH_MENU_LABELS+=("Update Hyprland / DMS")
            ORCH_MENU_ACTIONS+=("hyprland")
            ORCH_MENU_LABELS+=("Skip Hyprland — set up / update GNOME + apps")
            ORCH_MENU_ACTIONS+=("gnome")
            ORCH_MENU_LABELS+=("Set up / update both (GNOME + Hyprland)")
            ORCH_MENU_ACTIONS+=("both")
            ;;
        *)
            ORCH_MENU_LABELS+=("Full setup: GNOME + Hyprland")
            ORCH_MENU_ACTIONS+=("both")
            ORCH_MENU_LABELS+=("GNOME only (skip Hyprland)")
            ORCH_MENU_ACTIONS+=("gnome")
            ORCH_MENU_LABELS+=("Hyprland only (skip GNOME)")
            ORCH_MENU_ACTIONS+=("hyprland")
            ;;
    esac
    ORCH_MENU_LABELS+=("Customize stages, extras, login manager & update mode")
    ORCH_MENU_ACTIONS+=("customize")
    if (( ${DETECT_GNOME:-0} || ${DETECT_HYPRLAND:-0} || ${DETECT_DMS:-0} )); then
        ORCH_MENU_LABELS+=("Verify only (no package changes)")
        ORCH_MENU_ACTIONS+=("verify")
    fi
}

orch_print_smart_menu() {
    local i
    printf '\nWhat do you want to do?\n'
    for ((i = 0; i < ${#ORCH_MENU_LABELS[@]}; i++)); do
        printf '  %d) %s\n' "$((i + 1))" "${ORCH_MENU_LABELS[$i]}"
    done
    printf '  q) Quit\n'
}

orch_print_toggle_list() {
    local i number id mark
    for ((i = 0; i < ${#ORCH_TOGGLE_ORDER[@]}; i++)); do
        id=${ORCH_TOGGLE_ORDER[$i]}
        number=$((i + 4))
        mark=' '
        (( ${ORCH_SELECTED[$id]:-0} )) && mark='x'
        printf '  %2d) [%s] %s\n' "$number" "$mark" "$(orch_toggle_label "$id")"
    done
}

orch_customize_loop() {
    local choice i number id force_label
    local offset=4
    local max=$(( ${#ORCH_TOGGLE_ORDER[@]} + offset - 1 ))
    if ! _orch_any_selected; then
        orch_apply_preset_detected
    fi
    while true; do
        printf '\nCustomize setup — update: %s · Hyprland login: %s\n' \
            "$ORCH_UPDATE_MODE" "$ORCH_DM_CHOICE"
        printf '   1) Change preflight update mode (current: %s)\n' "$(orch_update_mode_label)"
        printf '   2) Change Hyprland login manager (current: %s)\n' "$(orch_dm_label)"
        force_label="no"
        (( ORCH_FORCE_DOTFILES )) && force_label="yes"
        printf '   3) Overwrite modified dotfiles with --force-dotfiles (current: %s)\n' "$force_label"
        orch_print_toggle_list
        printf '   0) Done — review the plan\n'
        printf '   q) Cancel customization\n'
        if ! choice=$(orch_prompt_line "Enter a number to change" "0"); then
            return 1
        fi
        case $choice in
            0) return 0 ;;
            q|Q) return 1 ;;
            1)
                case $ORCH_UPDATE_MODE in
                    upgrade) ORCH_UPDATE_MODE="refresh" ;;
                    refresh) ORCH_UPDATE_MODE="skip" ;;
                    *)       ORCH_UPDATE_MODE="upgrade" ;;
                esac
                ORCH_UPDATE_MODE_ASK=0
                ;;
            2)
                case $ORCH_DM_CHOICE in
                    greetd) ORCH_DM_CHOICE="sddm" ;;
                    sddm)   ORCH_DM_CHOICE="none" ;;
                    *)      ORCH_DM_CHOICE="greetd" ;;
                esac
                ;;
            3)
                if (( ORCH_FORCE_DOTFILES )); then
                    ORCH_FORCE_DOTFILES=0
                else
                    ORCH_FORCE_DOTFILES=1
                fi
                ;;
            *)
                if [[ $choice =~ ^[0-9]+$ ]] && (( choice >= offset && choice <= max )); then
                    number=$((choice - offset))
                    id=${ORCH_TOGGLE_ORDER[$number]}
                    orch_toggle_stage "$id"
                else
                    printf 'Please enter 0-%d, or q to cancel.\n' "$max" >&2
                fi
                ;;
        esac
    done
}

orch_print_plan_preview() {
    local idx=0 id
    local gnome_flag="no" hypr_flag="no"
    orch_plan_has_gnome_stages && gnome_flag="yes"
    orch_plan_has_hyprland_stages && hypr_flag="yes"
    banner "Plan preview"
    printf '  Update mode     : %s\n' "$(orch_update_mode_label)"
    printf '  GNOME stages    : %s\n' "$gnome_flag"
    printf '  Hyprland stages : %s\n' "$hypr_flag"
    if (( ${ORCH_SELECTED[hyprland]:-0} )); then
        printf '  Hyprland login  : %s\n' "$(orch_dm_label)"
    fi
    if (( ${ORCH_SELECTED[dotfiles]:-0} )); then
        printf '  Dotfiles user   : %s\n' "${TARGET_USER:-desktop user}"
    fi
    printf '\n'
    if (( ${#ORCH_PLAN[@]} == 0 )); then
        warn "No stages selected."
        return 0
    fi
    for id in "${ORCH_PLAN[@]}"; do
        idx=$((idx + 1))
        printf '  %2d) %s\n' "$idx" "$(orch_stage_title "$id")"
        printf '      What : %s\n' "$(orch_stage_detail "$id")"
        printf '      Run  : %s\n' "$(orch_stage_command_preview "$id")"
    done
    printf '\n'
    if (( ORCH_DRY_RUN )); then
        info "Dry run: each stage runs with --dry-run; no system changes will be made."
    fi
}

orch_confirm_plan_actions() {
    local reply
    if (( ORCH_AUTO_YES || ORCH_DRY_RUN )); then
        return 0
    fi
    while true; do
        if ! reply=$(orch_prompt_line "Run this plan? [Y]es / [c]ustomize / [q]uit" "y"); then
            return 1
        fi
        case ${reply,,} in
            y|yes) return 0 ;;
            c|customize)
                if orch_customize_loop; then
                    orch_build_plan
                    orch_print_plan_preview
                    if (( ${#ORCH_PLAN[@]} == 0 )); then
                        warn "No stages selected — customize again or quit."
                        continue
                    fi
                else
                    printf 'Customization cancelled — keeping the current plan.\n' >&2
                fi
                ;;
            q|quit) return 1 ;;
            *) printf 'Please answer y (run), c (customize), or q (quit).\n' >&2 ;;
        esac
    done
}

orch_ensure_update_mode() {
    # Ask the preflight update question when it was not pinned by CLI/customize.
    # Non-interactive runs keep the historical default (upgrade --refresh) so
    # --yes/--dry-run remain deterministic.
    if (( ! ORCH_UPDATE_MODE_ASK )); then
        return 0
    fi
    if (( ORCH_INTERACTIVE )); then
        orch_ask_update_mode
        return $?
    fi
    ORCH_UPDATE_MODE="upgrade"
    ORCH_UPDATE_MODE_ASK=0
    return 0
}

orch_smart_choose() {
    # Interactive smart flow: dynamic menu, preview, and plan confirmation.
    # The preflight update question is asked by orch_ensure_update_mode first.
    local choice action
    while true; do
        orch_build_smart_menu
        orch_print_smart_menu
        if ! choice=$(orch_prompt_line "Choose an option" "1"); then
            return 1
        fi
        case $choice in
            q|Q|quit|exit) return 1 ;;
        esac
        if [[ ! $choice =~ ^[0-9]+$ ]] \
            || (( choice < 1 || choice > ${#ORCH_MENU_LABELS[@]} )); then
            printf 'Please enter a number from 1 to %d, or q to quit.\n' "${#ORCH_MENU_LABELS[@]}" >&2
            continue
        fi
        action=${ORCH_MENU_ACTIONS[$((choice - 1))]}
        case $action in
            customize)
                if ! orch_customize_loop; then
                    continue
                fi
                ORCH_UPDATE_MODE_ASK=0
                ;;
            verify)   orch_apply_preset_verify ;;
            gnome)    orch_apply_preset_gnome ;;
            hyprland) orch_apply_preset_hyprland ;;
            both)     orch_apply_preset_both ;;
            *)        continue ;;
        esac
        orch_build_plan
        orch_print_plan_preview
        if (( ${#ORCH_PLAN[@]} == 0 )); then
            warn "No stages selected — choose another option or customize."
            continue
        fi
        if orch_confirm_plan_actions; then
            return 0
        fi
        printf 'Plan cancelled — nothing was changed.\n' >&2
    done
}

# ---------------------------------------------------------------------------
# Execution
# ---------------------------------------------------------------------------

_orch_run_dotfiles() {
    local -a args=()
    if (( ORCH_FORCE_DOTFILES )); then args+=(--force-dotfiles); fi
    if (( ORCH_DRY_RUN )); then args+=(--dry-run); fi
    if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
        bash "$SCRIPTS_DIR/dotfiles.sh" "${args[@]}"
        return
    fi
    if [[ -z ${TARGET_USER:-} ]]; then
        detect_target_user
    fi
    command -v runuser >/dev/null 2>&1 \
        || die "runuser is required to run dotfiles.sh as ${TARGET_USER}."
    local -a env_args=(
        HOME="$TARGET_HOME"
        USER="$TARGET_USER"
        LOGNAME="$TARGET_USER"
        XDG_CONFIG_HOME="$TARGET_HOME/.config"
        XDG_DATA_HOME="$TARGET_HOME/.local/share"
        XDG_STATE_HOME="$TARGET_HOME/.local/state"
        XDG_CACHE_HOME="$TARGET_HOME/.cache"
        PATH="$TARGET_HOME/.local/bin:/usr/local/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin"
    )
    [[ -n ${LANG:-} ]] && env_args+=("LANG=$LANG")
    runuser -u "$TARGET_USER" -- env -i "${env_args[@]}" \
        bash "$SCRIPTS_DIR/dotfiles.sh" "${args[@]}"
}

orch_run_stage() {
    local id=$1
    local -a args=()
    if (( ORCH_DRY_RUN )); then args+=(--dry-run); fi
    case $id in
        update)
            if [[ $ORCH_UPDATE_MODE == refresh ]]; then
                args+=(--refresh-only)
            fi
            bash "$SCRIPTS_DIR/00-system-update.sh" "${args[@]}"
            ;;
        repos)
            if (( ${ORCH_SELECTED[spicetify]:-0} )); then
                args+=(--spicetify)
            elif (( ${ORCH_SELECTED[spotify]:-0} )); then
                args+=(--spotify)
            fi
            bash "$SCRIPTS_DIR/01-repos-media.sh" "${args[@]}"
            ;;
        third_party)
            bash "$SCRIPTS_DIR/06-extra-apps.sh" --all "${args[@]}"
            ;;
        apps)
            if (( ${ORCH_SELECTED[flatpak]:-0} )); then args+=(--flatpak); fi
            bash "$SCRIPTS_DIR/02-apps-fonts.sh" "${args[@]}"
            ;;
        vencord)
            bash "$SCRIPTS_DIR/13-vencord.sh" "${args[@]}"
            ;;
        dev)
            if (( ${ORCH_SELECTED[optional]:-0} )); then args+=(--optional); fi
            if (( ${ORCH_SELECTED[lms]:-0} )); then args+=(--lms); fi
            bash "$SCRIPTS_DIR/03-dev.sh" "${args[@]}"
            ;;
        kvm)
            bash "$SCRIPTS_DIR/04-kvm.sh" "${args[@]}"
            ;;
        system)
            bash "$SCRIPTS_DIR/05-system.sh" "${args[@]}"
            ;;
        shell)
            if (( ORCH_FORCE_DOTFILES )); then args+=(--force-dotfiles); fi
            bash "$SCRIPTS_DIR/10-zsh.sh" "${args[@]}"
            ;;
        pentest)
            bash "$SCRIPTS_DIR/08-pentest.sh" --all "${args[@]}"
            ;;
        appearance)
            bash "$SCRIPTS_DIR/09-gnome-appearance.sh" "${args[@]}"
            ;;
        clipboard)
            bash "$SCRIPTS_DIR/11-clipboard.sh" "${args[@]}"
            ;;
        memory)
            bash "$SCRIPTS_DIR/12-memory.sh" "${args[@]}"
            ;;
        local_apps)
            bash "$SCRIPTS_DIR/14-local-apps.sh" "${args[@]}"
            ;;
        nvidia)
            bash "$SCRIPTS_DIR/nvidia-driver.sh" --branch auto "${args[@]}"
            ;;
        hyprland)
            case $ORCH_DM_CHOICE in
                sddm) args+=(--sddm) ;;
                none) args+=(--no-greeter) ;;
                *)    args+=(--greetd) ;;
            esac
            bash "$SCRIPTS_DIR/hyprland-dms.sh" "${args[@]}"
            ;;
        dotfiles)
            _orch_run_dotfiles
            ;;
        verify_gnome)
            bash "$SCRIPTS_DIR/99-verify.sh"
            ;;
        verify_hyprland)
            bash "$SCRIPTS_DIR/verify-hyprland.sh"
            ;;
        *)
            die "Unknown stage: $id"
            ;;
    esac
}

orch_print_stage_card() {
    local id=$1 index=$2 total=$3
    printf '\n%s── Stage %d/%d · %s%s\n' \
        "${C_BOLD:-}" "$index" "$total" "$(orch_stage_title "$id")" "${C_RESET:-}"
    printf '   What : %s\n' "$(orch_stage_detail "$id")"
    printf '   Run  : %s\n' "$(orch_stage_command_preview "$id")"
}

orch_print_run_summary() {
    local stage
    printf '\n%s── Run summary%s\n' "${C_BOLD:-}" "${C_RESET:-}"
    if (( ${#ORCH_RAN[@]} == 0 )); then
        printf '  Ran     : none\n'
    else
        printf '  Ran     :'
        for stage in "${ORCH_RAN[@]}"; do
            printf ' %s' "$(orch_stage_title "$stage")"
        done
        printf '\n'
    fi
    if (( ${#ORCH_SKIPPED[@]} > 0 )); then
        printf '  Skipped :'
        for stage in "${ORCH_SKIPPED[@]}"; do
            printf ' %s' "$(orch_stage_title "$stage")"
        done
        printf '\n'
    fi
    if [[ -n ${ORCH_FAILED_STAGE:-} ]]; then
        printf '  Failed  : %s\n' "$(orch_stage_title "$ORCH_FAILED_STAGE")"
    fi
    if [[ -n ${CURRENT_LOG:-} ]]; then
        printf '  Log     : %s\n' "$CURRENT_LOG"
    fi
}

orch_execute_plan() {
    local idx=0 total=${#ORCH_PLAN[@]} id action stop=0
    ORCH_RAN=()
    ORCH_SKIPPED=()
    ORCH_FAILED_STAGE=""
    if (( total == 0 )); then
        warn "No stages selected — nothing to run."
        return 0
    fi
    if (( ORCH_DRY_RUN )); then
        info "Dry run: no changes will be made."
    fi

    for id in "${ORCH_PLAN[@]}"; do
        idx=$((idx + 1))
        orch_print_stage_card "$id" "$idx" "$total"
        if (( ORCH_DRY_RUN )) && [[ $id == verify_gnome || $id == verify_hyprland ]]; then
            info "[dry-run] would run: $(orch_stage_command_preview "$id")"
            ORCH_SKIPPED+=("$id")
            continue
        fi
        if (( ORCH_INTERACTIVE && ! ORCH_AUTO_YES && ! ORCH_DRY_RUN )); then
            while true; do
                printf '   Run this stage now? [Y]es / [s]kip / [q]uit: ' >&2
                if ! IFS= read -r action; then
                    printf '\n' >&2
                    action="q"
                fi
                action=${action,,}
                action=${action//[[:space:]]/}
                case $action in
                    ""|y|yes)
                        break
                        ;;
                    s|skip|n|no)
                        ORCH_SKIPPED+=("$id")
                        printf '   Skipped: %s\n' "$(orch_stage_title "$id")"
                        continue 2
                        ;;
                    q|quit)
                        printf '   Stopped by user before: %s\n' "$(orch_stage_title "$id")"
                        ORCH_SKIPPED+=("$id")
                        local rest
                        for ((rest = idx; rest < total; rest++)); do
                            ORCH_SKIPPED+=("${ORCH_PLAN[$rest]}")
                        done
                        stop=1
                        break
                        ;;
                    *)
                        printf '   Please answer y (run), s (skip), or q (quit).\n' >&2
                        ;;
                esac
            done
            if (( stop )); then
                break
            fi
        fi
        info "Running: $(orch_stage_title "$id")"
        if ! orch_run_stage "$id"; then
            ORCH_FAILED_STAGE=$id
            err "Stage failed: $(orch_stage_title "$id")"
            orch_print_run_summary
            return 1
        fi
        ORCH_RAN+=("$id")
    done
    orch_print_run_summary
    [[ -z $ORCH_FAILED_STAGE ]]
}
