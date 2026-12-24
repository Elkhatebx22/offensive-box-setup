#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/detect.sh — read-only detection of installed desktops, login
#  managers, and launchers. Safe without root; shared by the smart Fedora
#  installer, the dashboard, and tests.
#
#  Environment overrides (tests / portability):
#    FEDORA_DISPLAY_MANAGER_LINK=/etc/systemd/system/display-manager.service
#    FEDORA_SYSTEMD_UNIT_DIR=/usr/lib/systemd/system
#    FEDORA_XSESSION_DIR=/usr/share/xsessions
#    FEDORA_WAYLAND_SESSION_DIR=/usr/share/wayland-sessions
#    FEDORA_APPLICATIONS_DIR=/usr/share/applications
#    FEDORA_FLATPAK_APPLICATIONS_DIR=/var/lib/flatpak/exports/share/applications
#    FEDORA_DETECT_HOME=<home directory to scan for user launchers>
#    FEDORA_DETECT_RPM_DB=<file with one installed RPM name per line; replaces rpm>
#    FEDORA_DETECT_CMD_DIR=<directory used instead of PATH for command lookup>
# =============================================================================
# shellcheck shell=bash
# shellcheck disable=SC2034  # DETECT_* globals are consumed by callers

DETECT_GNOME=0
DETECT_HYPRLAND=0
DETECT_DMS=0
DETECT_DESKTOP_MODE="none"
DETECT_DISPLAY_MANAGER="unknown"
DETECT_DISPLAY_MANAGERS=()
DETECT_LAUNCHERS=()
DETECT_DESKTOP_ENTRY_COUNT=0

_detect_pkg_installed() {
    if [[ -n ${FEDORA_DETECT_RPM_DB:-} ]]; then
        [[ -f $FEDORA_DETECT_RPM_DB ]] || return 1
        grep -qxF -- "$1" "$FEDORA_DETECT_RPM_DB" 2>/dev/null
        return $?
    fi
    command -v rpm >/dev/null 2>&1 || return 1
    rpm -q --quiet "$1" 2>/dev/null
}

_detect_cmd_present() {
    local cmd=$1 home=${2:-}
    if [[ -n ${FEDORA_DETECT_CMD_DIR:-} ]]; then
        [[ -x "$FEDORA_DETECT_CMD_DIR/$cmd" ]] && return 0
    else
        command -v "$cmd" >/dev/null 2>&1 && return 0
    fi
    [[ -n $home && -x "$home/.local/bin/$cmd" ]] && return 0
    return 1
}

_detect_file_present() {
    [[ -e $1 || -L $1 ]]
}

detect_display_manager() {
    # detect_display_manager — current display-manager.service target name.
    local link="${FEDORA_DISPLAY_MANAGER_LINK:-/etc/systemd/system/display-manager.service}"
    local target=""
    if [[ -L $link ]]; then
        target=$(readlink -f "$link" 2>/dev/null || true)
    fi
    case $target in
        */gdm.service|*/gdm-*.service) printf 'gdm\n' ;;
        */greetd.service) printf 'greetd\n' ;;
        */sddm.service) printf 'sddm\n' ;;
        *) printf 'unknown\n' ;;
    esac
}

detect_desktops() {
    local xs="${FEDORA_XSESSION_DIR:-/usr/share/xsessions}"
    local ws="${FEDORA_WAYLAND_SESSION_DIR:-/usr/share/wayland-sessions}"
    DETECT_GNOME=0
    DETECT_HYPRLAND=0
    DETECT_DMS=0

    if _detect_pkg_installed gnome-shell \
        || _detect_file_present "$ws/gnome.desktop" \
        || _detect_file_present "$ws/gnome-xorg.desktop" \
        || _detect_file_present "$xs/gnome.desktop"; then
        DETECT_GNOME=1
    fi
    if _detect_pkg_installed hyprland \
        || _detect_cmd_present Hyprland \
        || _detect_cmd_present hyprland \
        || _detect_file_present "$ws/hyprland-uwsm.desktop" \
        || _detect_file_present "$ws/hyprland.desktop"; then
        DETECT_HYPRLAND=1
    fi
    if _detect_pkg_installed dms \
        || _detect_pkg_installed dms-git \
        || _detect_cmd_present dms; then
        DETECT_DMS=1
    fi
}

detect_display_managers_installed() {
    local unit_dir="${FEDORA_SYSTEMD_UNIT_DIR:-/usr/lib/systemd/system}"
    local dm
    DETECT_DISPLAY_MANAGERS=()
    for dm in gdm greetd sddm; do
        if _detect_pkg_installed "$dm" || _detect_file_present "$unit_dir/${dm}.service"; then
            DETECT_DISPLAY_MANAGERS+=("$dm")
        fi
    done
}

_detect_launcher_present() {
    # _detect_launcher_present <cmd> <pkg> <desktop-file> <home>
    local cmd=$1 pkg=$2 desktop=$3 home=$4
    local apps_dir="${FEDORA_APPLICATIONS_DIR:-/usr/share/applications}"
    local flatpak_dir="${FEDORA_FLATPAK_APPLICATIONS_DIR:-/var/lib/flatpak/exports/share/applications}"
    if [[ -n $cmd ]] && _detect_cmd_present "$cmd" "$home"; then
        return 0
    fi
    if [[ -n $pkg ]] && _detect_pkg_installed "$pkg"; then
        return 0
    fi
    if [[ -n $desktop ]]; then
        [[ -f "$apps_dir/$desktop" ]] && return 0
        [[ -f "$flatpak_dir/$desktop" ]] && return 0
        [[ -n $home && -f "$home/.local/share/applications/$desktop" ]] && return 0
        [[ -n $home && -f "$home/.local/share/flatpak/exports/share/applications/$desktop" ]] && return 0
    fi
    return 1
}

detect_launchers() {
    # detect_launchers [home] — known desktop launchers/apps and .desktop count.
    local home="${1:-${FEDORA_DETECT_HOME:-}}"
    local apps_dir="${FEDORA_APPLICATIONS_DIR:-/usr/share/applications}"
    local flatpak_dir="${FEDORA_FLATPAK_APPLICATIONS_DIR:-/var/lib/flatpak/exports/share/applications}"
    local -a specs=(
        "kitty|kitty|kitty|kitty.desktop"
        "Dux Files|dfiles|dux-files|dev.duxlabs.files.desktop"
        "Dux Search|dsearch|dux-search|dsearch.desktop"
        "fuzzel|fuzzel|fuzzel|fuzzel.desktop"
        "wofi|wofi|wofi|wofi.desktop"
        "wlogout|wlogout|wlogout|wlogout.desktop"
        "Thunar|Thunar|Thunar|thunar.desktop"
        "Nautilus|nautilus|nautilus|org.gnome.Nautilus.desktop"
        "GNOME Terminal|gnome-terminal|gnome-terminal|org.gnome.Terminal.desktop"
        "Firefox|firefox|firefox|firefox.desktop"
        "Obsidian|obsidian|obsidian|md.obsidian.Obsidian.desktop"
        "Discord|discord|discord|discord.desktop"
        "VS Code|code|code|code.desktop"
    )
    local spec label cmd pkg desktop dir count=0 n
    DETECT_LAUNCHERS=()

    for spec in "${specs[@]}"; do
        IFS='|' read -r label cmd pkg desktop <<< "$spec"
        if _detect_launcher_present "$cmd" "$pkg" "$desktop" "$home"; then
            DETECT_LAUNCHERS+=("$label")
        fi
    done

    local -a dirs=("$apps_dir" "$flatpak_dir")
    if [[ -n $home ]]; then
        dirs+=(
            "$home/.local/share/applications"
            "$home/.local/share/flatpak/exports/share/applications"
        )
    fi
    for dir in "${dirs[@]}"; do
        [[ -d $dir ]] || continue
        n=$(find "$dir" -maxdepth 1 -type f -name '*.desktop' 2>/dev/null | wc -l)
        count=$((count + n))
    done
    DETECT_DESKTOP_ENTRY_COUNT=$count
}

detect_fedora_state() {
    # detect_fedora_state [home] — populate every DETECT_* variable.
    local home="${1:-${FEDORA_DETECT_HOME:-}}"
    detect_desktops
    DETECT_DISPLAY_MANAGER=$(detect_display_manager)
    detect_display_managers_installed
    detect_launchers "$home"
    if (( DETECT_GNOME && DETECT_HYPRLAND )); then
        DETECT_DESKTOP_MODE="both"
    elif (( DETECT_GNOME )); then
        DETECT_DESKTOP_MODE="gnome"
    elif (( DETECT_HYPRLAND )); then
        DETECT_DESKTOP_MODE="hyprland"
    else
        DETECT_DESKTOP_MODE="none"
    fi
}

_detect_word() {
    if (( $1 )); then printf 'installed'; else printf 'not installed'; fi
}

detect_desktop_summary() {
    # One-line plain-text summary of detected desktops and login manager.
    printf 'GNOME: %s · Hyprland: %s · DMS: %s · login: %s' \
        "$(_detect_word "$DETECT_GNOME")" \
        "$(_detect_word "$DETECT_HYPRLAND")" \
        "$(_detect_word "$DETECT_DMS")" \
        "$DETECT_DISPLAY_MANAGER"
}

detect_launchers_summary() {
    local out="" label
    if (( ${#DETECT_LAUNCHERS[@]} == 0 )); then
        printf 'none of the known launchers found'
        return 0
    fi
    for label in "${DETECT_LAUNCHERS[@]}"; do
        out+="${out:+, }${label}"
    done
    printf '%s' "$out"
}

print_detected_state() {
    # Human-readable scan report (no color, safe to call before logging setup).
    local dm_list="none detected" dm out=""
    if (( ${#DETECT_DISPLAY_MANAGERS[@]} > 0 )); then
        for dm in "${DETECT_DISPLAY_MANAGERS[@]}"; do
            out+="${out:+, }${dm}"
        done
        dm_list=$out
    fi
    printf 'Detected desktop state:\n'
    printf '  Desktop sessions : GNOME %s · Hyprland %s · DMS %s\n' \
        "$(_detect_word "$DETECT_GNOME")" \
        "$(_detect_word "$DETECT_HYPRLAND")" \
        "$(_detect_word "$DETECT_DMS")"
    printf '  Login manager    : %s (installed: %s)\n' \
        "$DETECT_DISPLAY_MANAGER" "$dm_list"
    printf '  Launchers/apps   : %s (%d desktop entries)\n' \
        "$(detect_launchers_summary)" "$DETECT_DESKTOP_ENTRY_COUNT"
}
