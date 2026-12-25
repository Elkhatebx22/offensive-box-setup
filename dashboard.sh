#!/usr/bin/env bash
set -euo pipefail
shopt -s checkwinsize 2>/dev/null || true

ROOT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$ROOT_DIR/lib/dashboard/config.sh"
source "$ROOT_DIR/lib/dashboard/ui.sh"
source "$ROOT_DIR/lib/dashboard/manifest.sh"
source "$ROOT_DIR/lib/dashboard/scan.sh"
source "$ROOT_DIR/lib/dashboard/remote.sh"

trap ui_restore_term EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

usage() {
    cat <<EOF
Usage: sudo $0

Interactive setup and maintenance menu for this computer.

What it does:
  1. Checks the computer without changing anything: which setup applies
     (Fedora desktop or Debian/Ubuntu server), whether shared tool versions
     match, which packages and tools are installed or missing, and the result
     of the last verification.
  2. Opens a menu for the detected setup. Use arrow keys or j/k to move,
     Enter to choose, Home/End/PgUp/PgDn to scroll, and q/Esc to go back.
     When run without an interactive terminal, type the item number instead.
  3. Runs the chosen action in the normal terminal so output stays visible,
     then returns to the menu. Actions that change the system ask you to
     confirm first; cancelling makes no changes.
  4. "Full system report" shows every missing package, tool, wordlist, and
     version mismatch in detail.
  5. System update actions can preview changes first (no changes) or install
     updates for Fedora (dnf upgrade --refresh) or Debian/Ubuntu (apt-get).
     The full Fedora and VPS setups also include updates.

Menus:
  Fedora desktop: checks, logs, updates, GNOME desktop setup, Hyprland/DMS
    add-on, security/pentest tools (including Burp Suite and Caido), SSH
    hardening, connect to a VPS over SSH, and refresh.
  Debian/Ubuntu server: checks, logs, updates, and the VPS security toolset.

"Preview" actions and the startup check never change anything. Real setup
actions run the project scripts and save their normal log files. Credentials
for "Connect to a VPS over SSH" stay in memory for that connection and are
cleared when you disconnect; nothing is written to disk. Set NO_COLOR=1 to
disable colors; non-UTF-8 locales use ASCII symbols; TERM=dumb uses the
numbered text prompts.

This dashboard needs administrator (root) access because it can change system
packages and remote servers. Run it with: sudo $0
EOF
}

for arg in "$@"; do
    case $arg in
        -h|--help) usage; exit 0 ;;
        *) printf 'Unknown option: %s\nRun with --help to see the valid options.\n' "$arg" >&2; exit 1 ;;
    esac
done

if (( EUID != 0 )); then
    printf '%sAdministrator access required.%s\n' "$C_RED" "$C_RESET" >&2
    printf 'This dashboard can change system packages and remote servers, so it must run as root.\n' >&2
    printf 'Run it with: sudo %s\n' "$0" >&2
    exit 1
fi

dashboard_init_context

NEED_RESCAN=1
DASHBOARD_NOTICE=""
DASHBOARD_FIRST_DRAW=1

fail_action() {
    ui_show_cursor
    ui_leave_fullscreen
    printf '\n%s%s%s %s\n' "$C_RED" "$UI_FAIL_GLYPH" "$C_RESET" "$*" >&2
    pause_return
}

finish_action_failure() {
    local rc=$1
    DASHBOARD_NOTICE="Action failed (exit code ${rc}). Review the messages above, then try again."
}

run_dashboard_action() {
    local rc=0
    run_cmd_interactive "$@" || rc=$?
    if (( rc != 0 )); then
        finish_action_failure "$rc"
        return "$rc"
    fi
    return 0
}

require_script() {
    local path=$1 label=$2
    if [[ ! -f $path || -L $path || ! -r $path ]]; then
        fail_action "Cannot run this action: ${label} is missing, unsafe (symlinked), or unreadable: ${path}"
        return 1
    fi
    return 0
}

require_executable() {
    local path=$1 label=$2
    if [[ ! -f $path || -L $path || ! -r $path || ! -x $path ]]; then
        fail_action "Cannot run this action: ${label} is missing, unsafe (symlinked), or not executable: ${path}"
        return 1
    fi
    return 0
}

require_target_user() {
    if [[ -z ${TARGET_USER_NAME:-} || -z ${TARGET_HOME:-} || ! -d ${TARGET_HOME:-} ]]; then
        fail_action "Could not find the desktop user account this action should use. Run the dashboard with sudo from your normal user account, then try again."
        return 1
    fi
    return 0
}

draw_dashboard_page() {
    local rescanned=0
    if (( NEED_RESCAN )); then
        refresh_scan_data
        NEED_RESCAN=0
        rescanned=1
    fi
    UI_MENU_TOP=6
    if (( UI_TTY )); then
        ui_enter_fullscreen
        ui_clear_screen
        print_fast_scan
    elif (( DASHBOARD_FIRST_DRAW || rescanned )); then
        print_fast_scan
    fi
    if [[ -n ${DASHBOARD_NOTICE:-} ]]; then
        ui_notice "$DASHBOARD_NOTICE" "$C_YEL"
        DASHBOARD_NOTICE=""
        UI_MENU_TOP=$((UI_MENU_TOP + 1))
    fi
    DASHBOARD_FIRST_DRAW=0
}

draw_remote_vps_page() {
    local rescanned=0
    if (( REMOTE_VPS_NEED_SCAN )); then
        refresh_remote_vps_scan || true
        REMOTE_VPS_NEED_SCAN=0
        rescanned=1
    fi
    UI_MENU_TOP=6
    if (( UI_TTY )); then
        ui_enter_fullscreen
        ui_clear_screen
        print_remote_vps_scan
    elif (( REMOTE_VPS_PAGE_DRAWN == 0 || rescanned )); then
        print_remote_vps_scan
    fi
    REMOTE_VPS_PAGE_DRAWN=1
    if [[ -n ${DASHBOARD_NOTICE:-} ]]; then
        ui_notice "$DASHBOARD_NOTICE" "$C_YEL"
        DASHBOARD_NOTICE=""
        UI_MENU_TOP=$((UI_MENU_TOP + 1))
    fi
}

leave_dashboard() {
    remote_vps_clear_credentials
    ui_show_cursor
    ui_leave_fullscreen
    printf '\nDashboard closed.\n'
}

action_verify_fedora() {
    require_script "$FEDORA_VERIFY_SCRIPT" "Fedora verification script" || return 0
    ui_begin_action "Check Fedora desktop setup"
    if run_dashboard_action bash "$FEDORA_VERIFY_SCRIPT"; then
        NEED_RESCAN=1
    fi
    pause_return
}

action_verify_hyprland() {
    require_script "$HYPRLAND_VERIFY_SCRIPT" "Hyprland verification script" || return 0
    ui_begin_action "Check Hyprland / DMS setup"
    if run_dashboard_action bash "$HYPRLAND_VERIFY_SCRIPT"; then
        NEED_RESCAN=1
    fi
    pause_return
}

action_verify_vps() {
    local verify_target="" source_label="" hunter_home=""
    if [[ -f $VPS_VERIFY_SNAPSHOT && ! -L $VPS_VERIFY_SNAPSHOT \
        && -r $VPS_VERIFY_SNAPSHOT && -x $VPS_VERIFY_SNAPSHOT ]]; then
        verify_target=$VPS_VERIFY_SNAPSHOT
        source_label="saved installer copy"
    elif [[ -f $INSTALL_VPS_SCRIPT && ! -L $INSTALL_VPS_SCRIPT \
        && -r $INSTALL_VPS_SCRIPT ]]; then
        verify_target=$INSTALL_VPS_SCRIPT
        source_label="project copy"
    fi
    if [[ -z $verify_target ]]; then
        fail_action "No VPS verification script was found. Install the VPS security toolset first, then try again."
        return 0
    fi
    if ! command -v runuser >/dev/null 2>&1; then
        fail_action "The 'runuser' command is not available, so verification cannot switch to the '${VPS_HUNTER_USER}' user."
        return 0
    fi
    if ! id -u "$VPS_HUNTER_USER" >/dev/null 2>&1; then
        fail_action "The restricted user '${VPS_HUNTER_USER}' does not exist. Install or repair the VPS security toolset first."
        return 0
    fi
    hunter_home=$(getent passwd "$VPS_HUNTER_USER" | cut -d: -f6 || true)
    if [[ -z $hunter_home || ! -d $hunter_home ]]; then
        fail_action "The home folder for user '${VPS_HUNTER_USER}' is missing."
        return 0
    fi
    ui_begin_action "Check VPS security toolset (using the ${source_label}, as user ${VPS_HUNTER_USER})"
    if run_dashboard_action runuser -u "$VPS_HUNTER_USER" -- env \
        "HOME=$hunter_home" \
        "USER=$VPS_HUNTER_USER" \
        "LOGNAME=$VPS_HUNTER_USER" \
        "PATH=/usr/local/bin:/usr/local/go/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin" \
        "LANG=C.UTF-8" \
        "LC_ALL=C.UTF-8" \
        bash --noprofile --norc "$verify_target" --verify; then
        NEED_RESCAN=1
    fi
    pause_return
}

action_parity() {
    local mode=${1:-}
    require_executable "$CHECK_PARITY_SCRIPT" "version-match check script" || return 0
    if [[ $mode == strict ]]; then
        ui_begin_action "Check that desktop and server versions match (strict)"
        run_dashboard_action bash "$CHECK_PARITY_SCRIPT" --strict || true
    else
        ui_begin_action "Check that desktop and server versions match"
        if run_dashboard_action bash "$CHECK_PARITY_SCRIPT"; then
            NEED_RESCAN=1
        fi
    fi
    pause_return
}

action_updates() {
    local mode=${1:-}
    require_executable "$CHECK_UPDATES_SCRIPT" "newer-version check script" || return 0
    if [[ $mode == strict ]]; then
        ui_begin_action "Check for newer tool versions (strict)"
        run_dashboard_action bash "$CHECK_UPDATES_SCRIPT" --strict || true
    else
        ui_begin_action "Check for newer tool versions"
        run_dashboard_action bash "$CHECK_UPDATES_SCRIPT" || true
    fi
    pause_return
}

action_show_details() {
    ui_begin_action "Full system report · ${TARGET_LABEL}"
    print_fast_scan_details
    pause_return
}

action_system_update_preview() {
    if [[ $TARGET == fedora ]]; then
        require_script "$FEDORA_SYSTEM_UPDATE_SCRIPT" "Fedora system update script" || return 0
        ui_begin_action "Preview Fedora updates (no changes)"
        run_dashboard_action bash "$FEDORA_SYSTEM_UPDATE_SCRIPT" --dry-run || true
    elif [[ $TARGET == vps ]]; then
        require_script "$INSTALL_VPS_SCRIPT" "VPS installer" || return 0
        ui_begin_action "Preview VPS updates (no changes)"
        run_dashboard_action bash "$INSTALL_VPS_SCRIPT" --dry-run --yes --only update || true
    else
        fail_action "System updates are not available for ${TARGET_LABEL}."
        return 0
    fi
    pause_return
}

action_system_update_apply() {
    if [[ $TARGET == fedora ]]; then
        require_script "$FEDORA_SYSTEM_UPDATE_SCRIPT" "Fedora system update script" || return 0
        ui_begin_action "Install Fedora updates"
        ui_note "Refreshes package lists and upgrades installed packages with dnf upgrade --refresh."
    elif [[ $TARGET == vps ]]; then
        require_script "$INSTALL_VPS_SCRIPT" "VPS installer" || return 0
        ui_begin_action "Install VPS updates"
        ui_note "Refreshes package lists and upgrades installed packages with apt-get upgrade."
    else
        fail_action "System updates are not available for ${TARGET_LABEL}."
        return 0
    fi
    if ! confirm_action "Install available system updates now?"; then
        DASHBOARD_NOTICE="Cancelled: no changes were made."
        return 0
    fi
    if [[ $TARGET == fedora ]]; then
        if run_dashboard_action bash "$FEDORA_SYSTEM_UPDATE_SCRIPT"; then
            NEED_RESCAN=1
        fi
    else
        if run_dashboard_action bash "$INSTALL_VPS_SCRIPT" --yes --only update; then
            NEED_RESCAN=1
        fi
    fi
    pause_return
}

action_fedora_preview() {
    require_script "$INSTALL_FEDORA_SCRIPT" "Fedora installer" || return 0
    ui_begin_action "Preview Fedora desktop setup (no changes)"
    run_dashboard_action bash "$INSTALL_FEDORA_SCRIPT" --dry-run --update --yes || true
    pause_return
}

action_fedora_apply() {
    require_script "$INSTALL_FEDORA_SCRIPT" "Fedora installer" || return 0
    ui_begin_action "Guided Fedora desktop setup"
    ui_note "Scans installed desktops and launchers, asks update/repo-refresh mode, lets you choose GNOME, Hyprland/DMS, both, or customize stages, shows the plan, then asks before each stage."
    if ! confirm_action "Open the guided Fedora desktop setup now?"; then
        DASHBOARD_NOTICE="Cancelled: no changes were made."
        return 0
    fi
    if run_dashboard_action bash "$INSTALL_FEDORA_SCRIPT"; then
        NEED_RESCAN=1
    fi
    pause_return
}

action_fedora_gnome_preview() {
    require_script "$INSTALL_FEDORA_SCRIPT" "Fedora installer" || return 0
    ui_begin_action "Preview GNOME desktop setup (no changes)"
    run_dashboard_action bash "$INSTALL_FEDORA_SCRIPT" --dry-run --gnome --update --yes || true
    pause_return
}

action_fedora_gnome_apply() {
    require_script "$INSTALL_FEDORA_SCRIPT" "Fedora installer" || return 0
    ui_begin_action "Install or repair the GNOME desktop setup"
    ui_note "Runs the GNOME + apps path; the installer still asks update mode, previews stages, and asks before each stage."
    if ! confirm_action "Install or repair the GNOME desktop setup now?"; then
        DASHBOARD_NOTICE="Cancelled: no changes were made."
        return 0
    fi
    if run_dashboard_action bash "$INSTALL_FEDORA_SCRIPT" --gnome; then
        NEED_RESCAN=1
    fi
    pause_return
}

action_hyprland_preview() {
    require_script "$INSTALL_HYPRLAND_SCRIPT" "Hyprland installer" || return 0
    ui_begin_action "Preview Hyprland / DMS setup (no changes)"
    run_dashboard_action bash "$INSTALL_HYPRLAND_SCRIPT" --dry-run --update --yes || true
    pause_return
}

action_hyprland_apply() {
    require_script "$INSTALL_HYPRLAND_SCRIPT" "Hyprland installer" || return 0
    ui_begin_action "Install or repair the Hyprland / DMS desktop"
    ui_note "Installs Hyprland + DMS with the shared repos/shell stages, optional dotfiles, and greetd/SDDM login setup (GNOME is optional). The installer asks update mode, previews the plan, and asks before each stage."
    if ! confirm_action "Install or repair the Hyprland / DMS desktop now?"; then
        DASHBOARD_NOTICE="Cancelled: no changes were made."
        return 0
    fi
    if run_dashboard_action bash "$INSTALL_HYPRLAND_SCRIPT"; then
        NEED_RESCAN=1
    fi
    pause_return
}

run_pentest() {
    local mode=$1 title=$2 confirm_prompt=$3
    shift 3
    require_script "$PENTEST_SCRIPT" "security tools script" || return 0
    ui_begin_action "$title"
    if [[ $mode == apply ]]; then
        if [[ -n $confirm_prompt ]] && ! confirm_action "$confirm_prompt"; then
            DASHBOARD_NOTICE="Cancelled: no changes were made."
            return 0
        fi
        if run_dashboard_action bash "$PENTEST_SCRIPT" "$@"; then
            NEED_RESCAN=1
        fi
    else
        run_dashboard_action bash "$PENTEST_SCRIPT" --dry-run "$@" || true
    fi
    pause_return
}

action_pentest_preview() {
    run_pentest preview \
        "Preview all security tools (no changes)" \
        "" --all
}

action_pentest_external() {
    run_pentest apply \
        "Install extra security tools for ${TARGET_USER_NAME:-the target user}" \
        "Install or update the extra security tools?" --external
}

action_pentest_wordlists() {
    run_pentest apply \
        "Install security wordlists and templates" \
        "Install or update the security wordlists and templates?" --wordlists
}

action_pentest_burp() {
    run_pentest apply \
        "Install Burp Suite for ${TARGET_USER_NAME:-the target user}" \
        "Install or update Burp Suite?" --burp
}

action_pentest_caido() {
    run_pentest apply \
        "Install Caido (desktop app and command line) for ${TARGET_USER_NAME:-the target user}" \
        "Install or update Caido?" --caido
}

action_pentest_all() {
    run_pentest apply \
        "Install the full security toolset" \
        "Install or update all security tools, wordlists, Burp Suite, and Caido?" --all
}

action_harden_status() {
    require_script "$HARDEN_SSH_SCRIPT" "SSH hardening script" || return 0
    require_target_user || return 0
    ui_begin_action "Show SSH / remote login security status for ${TARGET_USER_NAME}"
    run_dashboard_action bash "$HARDEN_SSH_SCRIPT" status --user "$TARGET_USER_NAME" || true
    pause_return
}

action_harden_preview() {
    local mode=$1 label=$2
    require_script "$HARDEN_SSH_SCRIPT" "SSH hardening script" || return 0
    require_target_user || return 0
    ui_begin_action "Preview ${label} remote login changes (no changes)"
    run_dashboard_action bash "$HARDEN_SSH_SCRIPT" full \
        --mode "$mode" --user "$TARGET_USER_NAME" --dry-run || true
    pause_return
}

action_harden_apply() {
    local mode=$1 label=$2
    require_script "$HARDEN_SSH_SCRIPT" "SSH hardening script" || return 0
    require_target_user || return 0
    ui_begin_action "Apply ${label} remote login security changes"
    if [[ $mode == openssh ]]; then
        ui_note "Needs a valid SSH public key in ${TARGET_HOME}/.ssh/authorized_keys. Without one, it stops before changing anything so you are not locked out."
    else
        ui_note "Keeps normal SSH (OpenSSH) working as a backup. Preview the changes first to review them."
    fi
    if ! confirm_action "Apply these ${label} changes now?"; then
        DASHBOARD_NOTICE="Cancelled: no changes were made."
        return 0
    fi
    if run_dashboard_action bash "$HARDEN_SSH_SCRIPT" full \
        --mode "$mode" --user "$TARGET_USER_NAME"; then
        NEED_RESCAN=1
    fi
    pause_return
}

action_remote_vps_connect() {
    if ! command -v ssh >/dev/null 2>&1; then
        fail_action "Cannot connect: the 'ssh' command is not installed on this computer."
        return 0
    fi
    ui_begin_action "Connect to a VPS over SSH"
    ui_note "Enter the server details next. Your key or password is kept only in memory for this connection and is cleared when you disconnect."
    if ! prompt_remote_vps_credentials; then
        DASHBOARD_NOTICE="Cancelled: no changes were made."
        return 0
    fi
    REMOTE_VPS_NEED_SCAN=1
    REMOTE_VPS_PAGE_DRAWN=0
    if ! refresh_remote_vps_scan; then
        local msg=${REMOTE_VPS_SCAN_ERROR:-Could not connect to the server or read its current status.}
        remote_vps_clear_credentials
        fail_action "$msg"
        return 0
    fi
    REMOTE_VPS_NEED_SCAN=0
    submenu_remote_vps
}

action_remote_vps_verify() {
    ui_begin_action "Check the VPS security toolset (${REMOTE_VPS_USER}@${REMOTE_VPS_HOST})"
    ui_note "Runs the saved VPS verification script as the restricted 'hunter' user. No system configuration is changed; a verification report/log is saved for hunter."
    if run_dashboard_action remote_vps_exec_stream "$(remote_vps_build_verify_script)"; then
        REMOTE_VPS_NEED_SCAN=1
    fi
    pause_return
}

action_remote_vps_update_preview() {
    ui_begin_action "Preview VPS updates (no changes)"
    ui_note "Runs a read-only upgrade simulation on ${REMOTE_VPS_USER}@${REMOTE_VPS_HOST} (port ${REMOTE_VPS_PORT}) using its current package lists; nothing is refreshed or changed."
    run_dashboard_action remote_vps_exec_stream "$(remote_vps_build_update_preview_script)" || true
    pause_return
}

action_remote_vps_update_apply() {
    ui_begin_action "Install updates on the VPS"
    ui_note "Refreshes package lists and upgrades installed packages on ${REMOTE_VPS_USER}@${REMOTE_VPS_HOST}."
    if ! confirm_action "Install available updates on the remote VPS now?"; then
        DASHBOARD_NOTICE="Cancelled: no changes were made."
        return 0
    fi
    if run_dashboard_action remote_vps_exec_stream "$(remote_vps_build_update_script)"; then
        REMOTE_VPS_NEED_SCAN=1
    fi
    pause_return
}

run_vps_confirmed() {
    local title=$1 confirm_prompt=$2
    shift 2
    require_script "$INSTALL_VPS_SCRIPT" "VPS installer" || return 0
    ui_begin_action "$title"
    if ! confirm_action "$confirm_prompt"; then
        DASHBOARD_NOTICE="Cancelled: no changes were made."
        return 0
    fi
    if run_dashboard_action bash "$INSTALL_VPS_SCRIPT" "$@"; then
        NEED_RESCAN=1
    fi
    pause_return
}

action_vps_list() {
    require_script "$INSTALL_VPS_SCRIPT" "VPS installer" || return 0
    ui_begin_action "Show VPS install stages and tool versions"
    run_dashboard_action bash "$INSTALL_VPS_SCRIPT" --list || true
    pause_return
}

action_vps_preview() {
    require_script "$INSTALL_VPS_SCRIPT" "VPS installer" || return 0
    ui_begin_action "Preview VPS security toolset install (no changes)"
    run_dashboard_action bash "$INSTALL_VPS_SCRIPT" --dry-run --yes || true
    pause_return
}

action_vps_apply() {
    run_vps_confirmed \
        "Install or repair the VPS security toolset (checks as user ${VPS_HUNTER_USER})" \
        "Install or repair the VPS security toolset now?" --yes
}

action_vps_force() {
    run_vps_confirmed \
        "Reinstall the entire VPS security toolset (checks as user ${VPS_HUNTER_USER})" \
        "Reinstall every VPS stage now? Existing tools will be rebuilt or reinstalled." --yes --force
}

prune_log_dirs() {
    local -a dirs=()
    if [[ $TARGET == vps ]]; then
        if [[ -e $VPS_LOG_DIR || -L $VPS_LOG_DIR ]]; then
            dirs+=("$VPS_LOG_DIR")
        fi
        if [[ -e $VPS_HUNTER_LOG_DIR || -L $VPS_HUNTER_LOG_DIR ]]; then
            dirs+=("$VPS_HUNTER_LOG_DIR")
        fi
    elif [[ -e $FEDORA_LOG_DIR || -L $FEDORA_LOG_DIR ]]; then
        dirs+=("$FEDORA_LOG_DIR")
    fi
    if (( ${#dirs[@]} > 0 )); then
        printf '%s\n' "${dirs[@]}"
    fi
}

run_prune_logs() {
    local mode=$1
    shift
    local dir failures=0
    for dir in "$@"; do
        printf '\n%s--- %s ---%s\n' "$C_CYAN" "$(short_display_path "$dir")" "$C_RESET"
        if ! bash "$PRUNE_LOGS_SCRIPT" "$mode" --days 30 --log-dir "$dir"; then
            failures=$((failures + 1))
        fi
    done
    (( failures == 0 ))
}

action_prune_preview() {
    require_script "$PRUNE_LOGS_SCRIPT" "old-log cleanup script" || return 0
    local -a dirs=()
    mapfile -t dirs < <(prune_log_dirs)
    ui_begin_action "Preview old-log cleanup (older than 30 days, no changes)"
    if (( ${#dirs[@]} == 0 )); then
        printf '  No log directories were found, so there is nothing to clean up.\n'
    else
        run_dashboard_action run_prune_logs --dry-run "${dirs[@]}" || true
    fi
    pause_return
}

action_prune_apply() {
    require_script "$PRUNE_LOGS_SCRIPT" "old-log cleanup script" || return 0
    local -a dirs=()
    mapfile -t dirs < <(prune_log_dirs)
    ui_begin_action "Delete log files older than 30 days"
    if (( ${#dirs[@]} == 0 )); then
        printf '  No log directories were found, so there is nothing to clean up.\n'
        pause_return
        return 0
    fi
    local display="" dir
    for dir in "${dirs[@]}"; do
        display+="${display:+, }$(short_display_path "$dir")"
    done
    ui_note "Permanently deletes old logs under ${display} and removes folders left empty."
    if ! confirm_action "Permanently delete logs older than 30 days?"; then
        DASHBOARD_NOTICE="Cancelled: no changes were made."
        return 0
    fi
    run_dashboard_action run_prune_logs --apply "${dirs[@]}" || true
    pause_return
}

collect_log_entries() {
    local -a dirs=()
    if [[ $TARGET == fedora ]]; then
        if [[ -d $FEDORA_LOG_DIR ]]; then
            dirs+=("$FEDORA_LOG_DIR")
        fi
    elif [[ $TARGET == vps ]]; then
        if [[ -d $VPS_LOG_DIR ]]; then
            dirs+=("$VPS_LOG_DIR")
        fi
        if [[ -d $VPS_HUNTER_LOG_DIR ]]; then
            dirs+=("$VPS_HUNTER_LOG_DIR")
        fi
    fi
    (( ${#dirs[@]} > 0 )) || return 0
    find "${dirs[@]}" -type f -name '*.log' \
        -printf '%T@\t%TY-%Tm-%Td %TH:%TM\t%p\n' 2>/dev/null \
        | sort -t $'\t' -k1,1nr | head -n 20 | cut -f2- || true
}

action_logs() {
    local -a paths=() labels=()
    local when path
    while true; do
        paths=()
        labels=()
        while IFS=$'\t' read -r when path; do
            [[ -n ${path:-} ]] || continue
            paths+=("$path")
            labels+=("${when}|$(short_display_path "$path")")
        done < <(collect_log_entries)

        ui_enter_fullscreen
        ui_clear_screen
        ui_header "Recent logs" "${TARGET_LABEL} · latest 20 log files"
        if (( ${#paths[@]} == 0 )); then
            printf '  No log files found yet. Run an action that saves a log, then come back.\n'
            pause_return
            return 0
        fi
        labels+=("$UI_BACK_LABEL|Return to logs & cleanup")
        UI_MENU_TOP=2
        if ! ui_menu_select "Choose a log file to read" "${labels[@]}"; then
            return 0
        fi
        if (( MENU_SELECTION == ${#paths[@]} )); then
            return 0
        fi
        path=${paths[$MENU_SELECTION]}
        ui_begin_action "Read log · $(short_display_path "$path")"
        printf '%s--- %s · last 100 lines ---%s\n' "$C_CYAN" "$path" "$C_RESET"
        tail -n 100 -- "$path" || true
        printf '%s--- end ---%s\n' "$C_CYAN" "$C_RESET"
        pause_return
    done
}

submenu_checks() {
    local verify_item
    if [[ $TARGET == vps ]]; then
        verify_item="Verify VPS security toolset|Check packages, tools, wordlists, and the '${VPS_HUNTER_USER}' user; saves a report"
    elif [[ $TARGET == fedora ]]; then
        verify_item="Verify Fedora desktop|Check the desktop setup and save a report"
    else
        verify_item="Run verification|Not available on this operating system"
    fi
    while true; do
        draw_dashboard_page
        if ! ui_menu_select "Checks & verification · ${TARGET_LABEL}" \
            "$verify_item" \
            "Full system report|Show installed and missing packages, tools, wordlists, and version details" \
            "Check version matches|Check that the desktop and server setups use the same tool versions" \
            "Strict version check|Same check, but fails when a shared Fedora package has no pinned version" \
            "Check for newer versions|Compare pinned versions with the latest releases; changes nothing" \
            "Strict newer-version check|Same check, but fails if an update exists or a version cannot be checked" \
            "Refresh status|Check this computer again; changes nothing" \
            "$UI_BACK_LABEL|Return to main menu"; then
            return 0
        fi
        case $MENU_SELECTION in
            0)
                if [[ $TARGET == vps ]]; then
                    action_verify_vps
                elif [[ $TARGET == fedora ]]; then
                    action_verify_fedora
                else
                    fail_action "Verification is not available for ${TARGET_LABEL}."
                fi
                ;;
            1) action_show_details ;;
            2) action_parity ;;
            3) action_parity strict ;;
            4) action_updates ;;
            5) action_updates strict ;;
            6) NEED_RESCAN=1 ;;
            *) return 0 ;;
        esac
    done
}

submenu_logs() {
    while true; do
        draw_dashboard_page
        if ! ui_menu_select "Logs & cleanup · ${TARGET_LABEL}" \
            "Read recent logs|Show the end of one of the 20 newest log files" \
            "Preview old-log cleanup|Show files older than 30 days; deletes nothing" \
            "Delete old logs (30+ days)|Confirm first; permanently deletes old log files" \
            "$UI_BACK_LABEL|Return to main menu"; then
            return 0
        fi
        case $MENU_SELECTION in
            0) action_logs ;;
            1) action_prune_preview ;;
            2) action_prune_apply ;;
            *) return 0 ;;
        esac
    done
}

submenu_system_update() {
    local apply_desc
    if [[ $TARGET == fedora ]]; then
        apply_desc="Confirm first; upgrades installed packages with dnf"
    else
        apply_desc="Confirm first; upgrades installed packages with apt-get"
    fi
    while true; do
        draw_dashboard_page
        if ! ui_menu_select "System updates · ${TARGET_LABEL}" \
            "Preview updates (no changes)|Show what would be upgraded; changes nothing" \
            "Install updates|${apply_desc}" \
            "$UI_BACK_LABEL|Return to main menu"; then
            return 0
        fi
        case $MENU_SELECTION in
            0) action_system_update_preview ;;
            1) action_system_update_apply ;;
            *) return 0 ;;
        esac
    done
}

submenu_fedora_setup() {
    local mode=${DETECT_DESKTOP_MODE:-none}
    local detected
    detected=$(detect_desktop_summary)
    while true; do
        draw_dashboard_page
        if ! ui_menu_select "Fedora desktop setup · ${detected}" \
            "Guided smart setup / update|Confirm first; scans desktops & asks GNOME/Hyprland, update mode, stages" \
            "Preview guided setup (no changes)|Show what the smart installer would do; changes nothing" \
            "GNOME desktop + apps|Preview or install/repair the GNOME path (${mode})" \
            "Hyprland / DMS desktop|Verify, preview, or install/repair Hyprland/DMS (${mode})" \
            "$UI_BACK_LABEL|Return to main menu"; then
            return 0
        fi
        case $MENU_SELECTION in
            0) action_fedora_apply ;;
            1) action_fedora_preview ;;
            2) submenu_fedora_base ;;
            3) submenu_hyprland ;;
            *) return 0 ;;
        esac
    done
}

submenu_fedora_base() {
    while true; do
        draw_dashboard_page
        if ! ui_menu_select "GNOME desktop setup" \
            "Preview GNOME setup|Show every GNOME stage without changing anything (includes updates)" \
            "Install or repair GNOME setup|Confirm first; asks update mode, previews, and asks before each stage" \
            "$UI_BACK_LABEL|Return to desktop setup"; then
            return 0
        fi
        case $MENU_SELECTION in
            0) action_fedora_gnome_preview ;;
            1) action_fedora_gnome_apply ;;
            *) return 0 ;;
        esac
    done
}

submenu_hyprland() {
    while true; do
        draw_dashboard_page
        if ! ui_menu_select "Hyprland / DMS desktop" \
            "Verify Hyprland / DMS|Check the setup and save a report" \
            "Preview Hyprland / DMS setup|Show every stage without changing anything (includes updates)" \
            "Install or repair Hyprland / DMS|Confirm first; asks update mode, login manager, stages, and dotfiles" \
            "$UI_BACK_LABEL|Return to desktop setup"; then
            return 0
        fi
        case $MENU_SELECTION in
            0) action_verify_hyprland ;;
            1) action_hyprland_preview ;;
            2) action_hyprland_apply ;;
            *) return 0 ;;
        esac
    done
}

submenu_pentest() {
    while true; do
        draw_dashboard_page
        if ! ui_menu_select "Security / pentest tools · ${TARGET_USER_NAME:-target user}" \
            "Preview full toolset|Show everything that would be installed; changes nothing" \
            "Install extra tools|Adds pinned command-line tools for your user account only" \
            "Install wordlists / templates|Adds SecLists, Assetnote, gf patterns, and nuclei templates" \
            "Install Burp Suite|Installs the pinned Burp Suite web security testing app" \
            "Install Caido|Installs the pinned Caido desktop app and command-line tool" \
            "Install everything|Installs all security packages, tools, wordlists, Burp Suite, and Caido" \
            "$UI_BACK_LABEL|Return to main menu"; then
            return 0
        fi
        case $MENU_SELECTION in
            0) action_pentest_preview ;;
            1) action_pentest_external ;;
            2) action_pentest_wordlists ;;
            3) action_pentest_burp ;;
            4) action_pentest_caido ;;
            5) action_pentest_all ;;
            *) return 0 ;;
        esac
    done
}

submenu_harden_ssh() {
    while true; do
        draw_dashboard_page
        if ! ui_menu_select "SSH / remote login security · ${TARGET_USER_NAME:-target user}" \
            "Show current status|Read-only summary of remote login and firewall settings" \
            "Preview Tailscale login changes|Show what would change for private Tailscale remote login; changes nothing" \
            "Apply Tailscale login changes|Confirm first; turns on Tailscale SSH and keeps normal SSH as a backup" \
            "Preview OpenSSH login changes|Show what would change for key-only remote login; changes nothing" \
            "Apply OpenSSH login changes|Confirm first; needs an SSH key and turns off password login" \
            "$UI_BACK_LABEL|Return to main menu"; then
            return 0
        fi
        case $MENU_SELECTION in
            0) action_harden_status ;;
            1) action_harden_preview tailscale-ssh "Tailscale SSH" ;;
            2) action_harden_apply tailscale-ssh "Tailscale SSH" ;;
            3) action_harden_preview openssh "OpenSSH" ;;
            4) action_harden_apply openssh "OpenSSH" ;;
            *) return 0 ;;
        esac
    done
}

submenu_vps_toolset() {
    while true; do
        draw_dashboard_page
        if ! ui_menu_select "VPS security toolset · ${TARGET_LABEL}" \
            "Show install stages|List the install steps and pinned tool versions" \
            "Preview install|Show every step without changing anything (includes updates)" \
            "Install or repair toolset|Confirm first; updates, installs, and verifies as user '${VPS_HUNTER_USER}'" \
            "Reinstall everything|Confirm first; rebuilds and reinstalls every stage" \
            "$UI_BACK_LABEL|Return to main menu"; then
            return 0
        fi
        case $MENU_SELECTION in
            0) action_vps_list ;;
            1) action_vps_preview ;;
            2) action_vps_apply ;;
            3) action_vps_force ;;
            *) return 0 ;;
        esac
    done
}

submenu_remote_vps() {
    while true; do
        draw_remote_vps_page
        if ! ui_menu_select "VPS over SSH · ${REMOTE_VPS_USER}@${REMOTE_VPS_HOST}" \
            "Refresh remote status|Check packages, tools, wordlists, and the last report again" \
            "Verify VPS toolset|Check the saved VPS installer and save a verification report/log" \
            "Preview updates (no changes)|Show which packages would be upgraded from current package lists; changes nothing" \
            "Install updates|Confirm first; updates installed packages on the VPS" \
            "$UI_BACK_LABEL|Disconnect and return to main menu"; then
            DASHBOARD_NOTICE="Disconnected from ${REMOTE_VPS_USER}@${REMOTE_VPS_HOST}. Connection details were cleared."
            remote_vps_clear_credentials
            return 0
        fi
        case $MENU_SELECTION in
            0) REMOTE_VPS_NEED_SCAN=1 ;;
            1) action_remote_vps_verify ;;
            2) action_remote_vps_update_preview ;;
            3) action_remote_vps_update_apply ;;
            *)
                DASHBOARD_NOTICE="Disconnected from ${REMOTE_VPS_USER}@${REMOTE_VPS_HOST}. Connection details were cleared."
                remote_vps_clear_credentials
                return 0
                ;;
        esac
    done
}

main() {
    while true; do
        draw_dashboard_page
        case $TARGET in
            fedora)
                build_fedora_main_menu
                if ! ui_menu_select "Main menu · Fedora workstation" \
                    "${DASH_MENU_LABELS[@]}"; then
                    leave_dashboard
                    return 0
                fi
                case ${DASH_MENU_ACTIONS[$MENU_SELECTION]:-exit} in
                    checks) submenu_checks ;;
                    logs) submenu_logs ;;
                    system_update) submenu_system_update ;;
                    desktop_setup) submenu_fedora_setup ;;
                    pentest) submenu_pentest ;;
                    harden_ssh) submenu_harden_ssh ;;
                    remote_vps) action_remote_vps_connect ;;
                    refresh) NEED_RESCAN=1 ;;
                    *)
                        leave_dashboard
                        return 0
                        ;;
                esac
                ;;
            vps)
                if ! ui_menu_select "Main menu · Debian/Ubuntu VPS" \
                    "Checks & verification|Verify the toolset, view reports, check versions, refresh status" \
                    "Logs & cleanup|Read recent logs and delete old logs" \
                    "System updates|Preview or install Debian/Ubuntu package updates" \
                    "VPS security toolset|List, preview, install/repair, or reinstall the toolset" \
                    "Refresh status|Check this server again; changes nothing" \
                    "Exit|Close the dashboard"; then
                    leave_dashboard
                    return 0
                fi
                case $MENU_SELECTION in
                    0) submenu_checks ;;
                    1) submenu_logs ;;
                    2) submenu_system_update ;;
                    3) submenu_vps_toolset ;;
                    4) NEED_RESCAN=1 ;;
                    *)
                        leave_dashboard
                        return 0
                        ;;
                esac
                ;;
            *)
                if ! ui_menu_select "Main menu · unsupported operating system" \
                    "Full system report|Show what this tool can and cannot check" \
                    "Refresh status|Check this computer again; changes nothing" \
                    "Check version matches|Check that the desktop and server setups use the same tool versions" \
                    "Check for newer versions|Compare pinned versions with the latest releases; changes nothing" \
                    "Logs & cleanup|Read recent logs and delete old logs" \
                    "Exit|Close the dashboard"; then
                    leave_dashboard
                    return 0
                fi
                case $MENU_SELECTION in
                    0) action_show_details ;;
                    1) NEED_RESCAN=1 ;;
                    2) action_parity ;;
                    3) action_updates ;;
                    4) submenu_logs ;;
                    *)
                        leave_dashboard
                        return 0
                        ;;
                esac
                ;;
        esac
    done
}

main "$@"
