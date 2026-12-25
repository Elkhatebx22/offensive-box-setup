#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/common.sh — shared helpers for Fedora 45 workstation scripts
#  (GNOME base stages and the optional Hyprland add-on).
#  Sourced by stage scripts; do not run directly.
# =============================================================================

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$LIB_DIR/../.." && pwd)"
# shellcheck disable=SC2034  # consumed by stage scripts / sourced lib helpers
SCRIPTS_DIR="$ROOT_DIR/scripts/fedora"

USER_APPS_DOC="$ROOT_DIR/manifests/fedora-user-apps.ini"
# shellcheck disable=SC2034  # consumed by stage scripts / sourced lib helpers
SECURITY_TOOLS_DOC="$ROOT_DIR/manifests/fedora-pentest.ini"
# Fedora stage scripts read their package sections from manifests/*.ini;
# keep these aliases for the stage entrypoints.
# shellcheck disable=SC2034  # consumed by stage scripts / sourced lib helpers
SYS_APPS_FILE="$USER_APPS_DOC"
# shellcheck disable=SC2034  # consumed by stage scripts / sourced lib helpers
USER_APPS_FILE="$USER_APPS_DOC"
# shellcheck disable=SC2034  # consumed by stage scripts / sourced lib helpers
DRIVERS_HELPERS_FILE="$USER_APPS_DOC"

EDITION="${EDITION:-gnome}"
SCRIPT_NAME="${SCRIPT_NAME:-$(basename "$0" .sh)}"
DRY_RUN="${DRY_RUN:-0}"

STATE_DIR="${FEDORA_SETUP_STATE_DIR:-/var/lib/fedora45-setup-${EDITION}}"
LOG_DIR="$ROOT_DIR/logs/$SCRIPT_NAME"
CURRENT_LOG=""
TARGET_USER=""
TARGET_HOME=""
# shellcheck disable=SC2034  # consumed by stage scripts / sourced lib helpers
TARGET_GROUP=""
# shellcheck disable=SC2034  # consumed by stage scripts / sourced lib helpers
TARGET_UID=""

# ---------- output / logging ----------
if [[ -t 2 ]]; then
    C_RESET=$'\e[0m'; C_BOLD=$'\e[1m'; C_RED=$'\e[1;31m'
    C_GREEN=$'\e[1;32m'; C_YEL=$'\e[1;33m'; C_BLUE=$'\e[1;34m'; C_CYAN=$'\e[1;36m'
else
    C_RESET='' ; C_BOLD='' ; C_RED='' ; C_GREEN='' ; C_YEL='' ; C_BLUE='' ; C_CYAN=''
fi

_log_write() {
    [[ -n $CURRENT_LOG ]] && printf '[%s] %s\n' "$(date '+%F %T')" "$*" >> "$CURRENT_LOG" 2>/dev/null || true
}

info() { printf '%s %s\n' "${C_BLUE}==>${C_RESET}" "$*" ; _log_write "INFO  $*"; }
ok()   { printf '%s %s\n' "${C_GREEN}✓${C_RESET}"   "$*" ; _log_write "OK    $*"; }
warn() { printf '%s %s\n' "${C_YEL}!${C_RESET}"     "$*" ; _log_write "WARN  $*"; }
err()  { printf '%s %s\n' "${C_RED}✗${C_RESET}"     "$*" >&2 ; _log_write "ERROR $*"; }
die()  { err "$@"; _log_write "FATAL $*"; exit 1; }

step() { printf '\n%s── %s%s\n' "$C_BOLD" "$*" "$C_RESET"; _log_write "STEP  $*"; }
banner() {
    printf '\n%s%s▸ %s%s\n' "$C_BOLD" "$C_CYAN" "$*" "$C_RESET"
    _log_write "BANNER $*"
}

_init_log_file() {
    # _init_log_file <dir> — create a fresh 0640 log file safely; sets
    # LOG_DIR/CURRENT_LOG on success.
    local dir=$1 stamp base candidate n=1
    mkdir -p "$dir" 2>/dev/null || return 1
    [[ -d $dir && -w $dir ]] || return 1
    stamp=$(date +%Y%m%d-%H%M%S)
    base="$dir/$stamp"
    while (( n < 1000 )); do
        if (( n == 1 )); then candidate="${base}.log"; else candidate="${base}-${n}.log"; fi
        if [[ ! -e $candidate && ! -L $candidate ]]; then
            if (umask 027; set -C; : > "$candidate") 2>/dev/null; then
                chmod 0640 "$candidate" 2>/dev/null || true
                LOG_DIR=$dir
                CURRENT_LOG=$candidate
                return 0
            fi
        fi
        n=$((n + 1))
    done
    return 1
}

init_logging() {
    umask 027
    if [[ $DRY_RUN == 1 ]]; then
        # Dry-run does not need writable state (and must not create predictable
        # world-writable /tmp state directories).
        STATE_DIR=""
    elif [[ $EUID -eq 0 ]]; then
        STATE_DIR="${FEDORA_SETUP_STATE_DIR:-/var/lib/fedora45-setup-${EDITION}}"
    else
        STATE_DIR="${FEDORA_SETUP_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/fedora45-setup-${EDITION}/state}"
    fi

    # Prefer the repo logs directory; fall back to a per-user (or root) state
    # log directory when the repo tree is not writable (e.g. root-run logs
    # already exist and a user-local stage runs afterwards).
    local -a log_candidates=()
    if [[ -n ${FEDORA_SETUP_LOG_DIR:-} ]]; then
        log_candidates+=("$FEDORA_SETUP_LOG_DIR/$SCRIPT_NAME")
    else
        log_candidates+=("$ROOT_DIR/logs/$SCRIPT_NAME")
        if [[ $EUID -eq 0 ]]; then
            log_candidates+=("/var/log/fedora45-setup-${EDITION}/$SCRIPT_NAME")
        else
            log_candidates+=("${XDG_STATE_HOME:-$HOME/.local/state}/fedora45-setup-${EDITION}/logs/$SCRIPT_NAME")
        fi
    fi

    CURRENT_LOG=""
    local candidate parent chosen_dir=""
    for candidate in "${log_candidates[@]}"; do
        parent=$(dirname "$candidate")
        if [[ -L $candidate || -L $parent ]]; then
            die "Refusing to use symlinked log path: $candidate"
        fi
        if _init_log_file "$candidate"; then
            chosen_dir=$candidate
            break
        fi
    done
    if [[ -n $chosen_dir ]]; then
        LOG_DIR=$chosen_dir
        _log_write "==== ${SCRIPT_NAME} started (edition=${EDITION}, user=$(id -un), dry_run=${DRY_RUN}) ===="
    else
        LOG_DIR=${log_candidates[0]}
        printf '! Could not create a log file under %s\n' "$LOG_DIR" >&2
    fi

    if [[ -n $STATE_DIR ]]; then
        if [[ -L $STATE_DIR ]]; then
            die "Refusing symlinked state directory: $STATE_DIR"
        fi
        if [[ $EUID -eq 0 ]]; then
            mkdir -p "$STATE_DIR" 2>/dev/null || die "Could not create state directory: $STATE_DIR"
        else
            mkdir -p "$STATE_DIR" 2>/dev/null || true
        fi
        if [[ -d $STATE_DIR && -w $STATE_DIR ]] && [[ ${NO_SETUP_LOCK:-0} != 1 ]] \
            && [[ ${FEDORA_SETUP_LOCK_HELD:-0} != 1 ]]; then
            exec {SETUP_LOCK_FD}>"$STATE_DIR/setup.lock" \
                || die "Could not open setup lock: $STATE_DIR/setup.lock"
            flock -n "$SETUP_LOCK_FD" \
                || die "Another setup script is already running (lock: $STATE_DIR/setup.lock)."
            export FEDORA_SETUP_LOCK_HELD=1
        fi
    fi
}

# Standard lifecycle: root + OS check + logging, optional banner.
stage_init() {
    require_root
    require_fedora45
    init_logging
    if [[ -n ${1:-} ]]; then banner "$1"; fi
}

require_non_root() {
    [[ $EUID -ne 0 ]] || die "Please run this script as your normal user, WITHOUT sudo: $0"
}

# Lifecycle for user-owned stages that must not run as root (dotfiles.sh).
user_stage_init() {
    require_non_root
    require_fedora45
    init_logging
    detect_target_user
    if [[ -n ${1:-} ]]; then banner "$1"; fi
}

stage_done() {
    banner "${1:-Complete}"
    if [[ -n $CURRENT_LOG ]]; then
        info "Log: $CURRENT_LOG"
    else
        warn "Log unavailable"
    fi
}

# ---------- command execution ----------
_run_logged_impl() {
    # _run_logged_impl <ignore-failure> <failure-prefix> <display> <cmd...>
    # Keeps command status independent of logging/tee failures. Returns the
    # command's actual status when failure is ignored; dies otherwise.
    local ignore=$1 fail_prefix=$2 display=$3
    shift 3
    local -a st=()
    local rc
    if [[ -n $CURRENT_LOG && -w $CURRENT_LOG ]]; then
        set +e
        "$@" 2>&1 | tee -a "$CURRENT_LOG"
        st=("${PIPESTATUS[@]}")
        set -e
        if (( ${st[1]:-0} != 0 )); then
            warn "Could not append command output to log: $CURRENT_LOG"
        fi
        rc=${st[0]:-1}
    else
        set +e
        "$@" 2>&1
        rc=$?
        set -e
    fi
    if (( rc != 0 )); then
        if (( ignore )); then
            warn "Command failed (ignored): ${display}"
            return "$rc"
        fi
        die "${fail_prefix}${display}"
    fi
    return 0
}

_run_logged() {
    # _run_logged <ignore-failure> <display> <cmd...>
    local ignore=$1 display=$2
    shift 2
    _run_logged_impl "$ignore" "Command failed: " "$display" "$@"
}

run() {
    if [[ $DRY_RUN == 1 ]]; then
        info "[dry-run] would run: $*"
        _log_write "DRYRUN $*"
        return 0
    fi
    info "Run: $*"
    _run_logged 0 "$*" "$@"
}

run_try() {
    # Returns the command's real status (warned, never fatal). Callers under
    # `set -e` must intentionally handle a nonzero status (`|| true`, `if !`).
    if [[ $DRY_RUN == 1 ]]; then
        info "[dry-run] would run (failure ignored): $*"
        _log_write "DRYRUN(try) $*"
        return 0
    fi
    _run_logged 1 "$*" "$@" || return $?
    return 0
}

# ---------- preflight checks ----------
require_root() {
    if [[ $DRY_RUN == 1 ]]; then
        info "[dry-run] root check skipped"
        return 0
    fi
    [[ $EUID -eq 0 ]] || die "This script must run as root: sudo $0"
}

require_fedora45() {
    local id ver
    id=$(awk -F= '$1=="ID"{gsub(/"/,"",$2); print $2; exit}' /etc/os-release 2>/dev/null || true)
    ver=$(awk -F= '$1=="VERSION_ID"{gsub(/"/,"",$2); print $2; exit}' /etc/os-release 2>/dev/null || true)
    [[ $id == fedora && $ver == 45 ]] || die "This script targets Fedora 45 (found: ${id:-?} ${ver:-?})."
}

require_network() {
    if [[ $DRY_RUN == 1 ]]; then
        info "[dry-run] network check skipped"
        return 0
    fi
    info "Checking network..."
    if command -v curl &>/dev/null; then
        timeout 20 curl -fsI --max-time 15 https://download1.rpmfusion.org/ &>/dev/null \
            || die "No internet access (cannot reach download1.rpmfusion.org). Connect and retry."
    else
        getent hosts download1.rpmfusion.org &>/dev/null \
            || die "No network/DNS (cannot resolve download1.rpmfusion.org)."
    fi
    ok "Network reachable."
}

detect_target_user() {
    if [[ $EUID -ne 0 ]]; then
        # Non-root stages always target the invoking user; never trust
        # inherited SUDO_USER/PKEXEC_UID variables in that case.
        TARGET_USER=$(id -un)
    elif [[ -n ${SUDO_USER:-} && $SUDO_USER != root ]]; then
        TARGET_USER="$SUDO_USER"
    elif [[ -n ${PKEXEC_UID:-} ]]; then
        TARGET_USER=$(getent passwd "$PKEXEC_UID" | cut -d: -f1)
    else
        TARGET_USER=$(awk -F: '$3>=1000 && $3<60000 && $7 !~ /(nologin|false)$/ {print $1; exit}' /etc/passwd)
    fi
    [[ -n ${TARGET_USER:-} ]] || die "Could not detect a regular user. Run with: sudo $0"
    # Populate and validate TARGET_HOME / TARGET_GROUP / TARGET_UID once.
    load_target_user_vars
    info "Target user: $TARGET_USER (${TARGET_HOME})"
}

require_cmds() {
    # require_cmds <cmd...> — fatal when any required command is missing.
    local c missing=()
    for c in "$@"; do
        command -v "$c" >/dev/null 2>&1 || missing+=("$c")
    done
    (( ${#missing[@]} == 0 )) || die "Missing prerequisite command(s): ${missing[*]}"
}

repo_enabled() {
    # repo_enabled <repo-id> — true only when dnf reports the repo enabled.
    local id=$1
    dnf -q repolist --enabled 2>/dev/null \
        | awk -v id="$id" '$1 == id { found=1 } END { exit !found }'
}

copr_repo_id() {
    # copr_repo_id <owner/project> — Fedora COPR repo id used by dnf.
    printf 'copr:copr.fedorainfracloud.org:%s\n' "${1/\//:}"
}

copr_enabled() {
    # copr_enabled <owner/project> — true only when the COPR repo is enabled.
    repo_enabled "$(copr_repo_id "$1")"
}

# ---------- package lists ----------
require_pkg_file() {
    [[ -f $1 ]] || die "Package list not found: $1"
}

read_pkg_section() {
    # read_pkg_section <file> <section> — trimmed entries; comments/blanks skipped.
    local file=$1 section=$2
    [[ -f $file ]] || return 0
    awk -v want="[$section]" '
        { line=$0; sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line) }
        line == "" || line ~ /^#/ { next }
        line ~ /^\[[^]]+\]$/ { in_section = (line == want); next }
        in_section { print line }
    ' "$file"
}

# ---------- packages ----------
pkg_installed() { rpm -q --quiet "$1" 2>/dev/null; }

pkg_available() {
    if [[ ${DRY_RUN:-0} == 1 ]]; then
        info "[dry-run] would check $1 with dnf repoquery --available; assuming available"
        _log_write "DRYRUN dnf repoquery --available $1"
        return 0
    fi
    dnf -q repoquery --available --qf '%{name}\n' "$1" 2>/dev/null | grep -qxF "$1"
}

install_pkgs() {
    # install_pkgs [--allowerasing] [--no-weak-deps] [--allow-unavailable] <pkg...>
    # Required packages fail the stage by default. Use --allow-unavailable only
    # for explicitly best-effort groups.
    local allow_erase=false no_weak_deps=false allow_unavailable=false
    while [[ ${1:-} == --* ]]; do
        case $1 in
            --allowerasing) allow_erase=true; shift ;;
            --no-weak-deps) no_weak_deps=true; shift ;;
            --allow-unavailable) allow_unavailable=true; shift ;;
            *) die "install_pkgs: unknown flag: $1" ;;
        esac
    done

    local -a to_install=() already=() notinstalled=() opts=(-y)
    local -A seen=()
    local p

    for p in "$@"; do
        [[ -z $p || -n ${seen[$p]:-} ]] && continue
        seen[$p]=1
        if pkg_installed "$p"; then already+=("$p"); else to_install+=("$p"); fi
    done

    if (( ${#already[@]} )); then
        info "Already installed (${#already[@]}): ${already[*]}"
    fi
    if (( ${#to_install[@]} == 0 )); then
        ok "Group complete — nothing new to install."
        return 0
    fi

    if $allow_erase; then opts+=(--allowerasing); fi
    if $no_weak_deps; then opts+=(--setopt=install_weak_deps=False); fi
    if $allow_unavailable; then opts+=(--skip-unavailable); fi

    if [[ $DRY_RUN == 1 ]]; then
        info "[dry-run] would install (${#to_install[@]}): ${to_install[*]}"
        return 0
    fi

    info "Installing (${#to_install[@]}): ${to_install[*]}"
    run dnf install "${opts[@]}" "${to_install[@]}"

    for p in "${to_install[@]}"; do
        pkg_installed "$p" || notinstalled+=("$p")
    done
    if (( ${#notinstalled[@]} )); then
        if $allow_unavailable; then
            warn "NOT installed (best-effort group): ${notinstalled[*]}"
        else
            die "Required packages were not installed: ${notinstalled[*]}"
        fi
    fi
    ok "Group done."
}

install_pkg_section() {
    # install_pkg_section <file> <section> [install_pkgs flags...]
    local file=$1 section=$2
    shift 2
    require_pkg_file "$file"
    local -a pkgs=()
    mapfile -t pkgs < <(read_pkg_section "$file" "$section")
    (( ${#pkgs[@]} )) || die "No packages found in [$section] of $file"
    install_pkgs "$@" "${pkgs[@]}"
}

# ---------- files / services ----------
assert_not_symlink_path() {
    # Reject any existing symlink component in an absolute path.
    local path=$1 cur="" part
    [[ $path == /* ]] || path="$PWD/$path"
    local -a parts=()
    IFS='/' read -ra parts <<< "${path#/}"
    for part in "${parts[@]}"; do
        [[ -z $part ]] && continue
        cur+="/$part"
        if [[ -L $cur ]]; then
            die "Refusing symlink path component: $cur"
        fi
    done
}

_atomic_write_file() {
    # _atomic_write_file <path> <content-on-stdin> [mode]
    local f=$1 mode=${2:-0644} dir tmp
    dir=$(dirname "$f")
    [[ -L $f ]] && die "Refusing to write through symlink: $f"
    if [[ $DRY_RUN == 1 ]]; then
        info "[dry-run] would write: $f"
        cat > /dev/null
        return 0
    fi
    assert_not_symlink_path "$f"
    mkdir -p "$dir" || die "Failed to create directory: $dir"
    tmp=$(mktemp "${f}.tmp.XXXXXX") || die "Failed to create temp file for: $f"
    if ! cat > "$tmp"; then
        rm -f "$tmp"
        die "Failed to write: $f"
    fi
    if [[ -f $f ]]; then
        chmod --reference="$f" "$tmp" 2>/dev/null || chmod "$mode" "$tmp"
        if [[ $EUID -eq 0 ]]; then
            chown --reference="$f" "$tmp" 2>/dev/null || true
        fi
    else
        chmod "$mode" "$tmp"
    fi
    mv -f "$tmp" "$f" || { rm -f "$tmp"; die "Failed to replace: $f"; }
}

write_if_absent() {
    local f=$1
    [[ -L $f ]] && die "Refusing to write through symlink: $f"
    if [[ -e $f ]]; then
        info "Config exists, keeping: $f"
        cat > /dev/null
        return 0
    fi
    _atomic_write_file "$f" 0644
    [[ $DRY_RUN == 1 ]] || ok "Wrote: $f"
}

write_file_backup() {
    # write_file_backup <path> < content — backs up an existing file once (*.orig-f45)
    local f=$1
    [[ -L $f ]] && die "Refusing to write through symlink: $f"
    if [[ $DRY_RUN == 1 ]]; then
        info "[dry-run] would write: $f"
        cat > /dev/null
        return 0
    fi
    [[ -L ${f}.orig-f45 ]] && die "Refusing symlinked backup path: ${f}.orig-f45"
    assert_not_symlink_path "$f"
    mkdir -p "$(dirname "$f")" || die "Failed to create directory for: $f"
    if [[ -f $f && ! -e ${f}.orig-f45 ]]; then
        cp -a "$f" "${f}.orig-f45" || die "Failed to back up: $f"
        info "Backed up $f -> ${f}.orig-f45"
    fi
    _atomic_write_file "$f" 0644
    ok "Wrote: $f"
}

enable_service_now() {
    local svc=$1 unit=$1
    [[ $unit == *.* ]] || unit="${unit}.service"
    if [[ $DRY_RUN == 1 ]]; then
        info "[dry-run] would enable --now $svc"
        _log_write "DRYRUN systemctl enable --now $svc"
        return 0
    fi
    if systemctl cat "$unit" >/dev/null 2>&1; then
        run systemctl enable --now "$unit"
    else
        warn "Unit not found (skipped): $svc"
    fi
}

ensure_flathub() {
    if flatpak remotes 2>/dev/null | grep -q '^flathub'; then
        info "Flathub remote already exists."
    else
        run flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
    fi
}

ensure_flatpak_apps() {
    # ensure_flatpak_apps <app-id...> — ensures flatpak/Flathub and installs
    # only the apps that are missing (idempotent, batched setup).
    (( $# )) || return 0
    install_pkgs flatpak
    ensure_flathub
    local app
    for app in "$@"; do
        if command -v flatpak &>/dev/null && flatpak info --system "$app" &>/dev/null; then
            info "$app Flatpak already installed."
        else
            run flatpak install --system -y --noninteractive flathub "$app"
        fi
    done
}

ensure_flatpak_app() {
    # ensure_flatpak_app <app-id> — ensures flatpak/Flathub and installs if missing.
    ensure_flatpak_apps "$1"
}

# ---------- shared libraries ----------
# shellcheck source=defaults.sh
source "$LIB_DIR/defaults.sh"
# shellcheck source=user.sh
source "$LIB_DIR/user.sh"
# shellcheck source=archive.sh
source "$LIB_DIR/archive.sh"
# shellcheck source=pins.sh
source "$LIB_DIR/pins.sh"
# shellcheck source=hardware.sh
source "$LIB_DIR/hardware.sh"
# shellcheck source=gnome.sh
source "$LIB_DIR/gnome.sh"
# shellcheck source=verify.sh
source "$LIB_DIR/verify.sh"
# shellcheck source=display-manager.sh
source "$LIB_DIR/display-manager.sh"
# shellcheck source=systemd-user.sh
source "$LIB_DIR/systemd-user.sh"
# shellcheck source=tools.sh
source "$LIB_DIR/tools.sh"
# shellcheck source=local-apps.sh
source "$LIB_DIR/local-apps.sh"
# shellcheck source=pentest.sh
source "$LIB_DIR/pentest.sh"
# shellcheck source=pentest-install.sh
source "$LIB_DIR/pentest-install.sh"
