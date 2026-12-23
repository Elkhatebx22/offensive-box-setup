#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/user.sh — target-user context helpers (sourced by lib/fedora/common.sh)
#  Requires the caller to populate TARGET_USER / TARGET_HOME / TARGET_GROUP /
#  TARGET_UID (see detect_target_user in common.sh).
# =============================================================================

# Set to 1 by GNOME stages that call gsettings; enables dbus-run-session fallback
# when the target user has no live session bus.
USER_RUN_DBUS="${USER_RUN_DBUS:-0}"

target_user_env_args() {
    # target_user_env_args <nameref-array> — sanitized environment allowlist.
    local -n _out=$1
    _out=(
        HOME="$TARGET_HOME"
        USER="$TARGET_USER"
        LOGNAME="$TARGET_USER"
        PATH="$TARGET_HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
        XDG_CONFIG_HOME="$TARGET_HOME/.config"
        XDG_DATA_HOME="$TARGET_HOME/.local/share"
        XDG_STATE_HOME="$TARGET_HOME/.local/state"
        XDG_CACHE_HOME="$TARGET_HOME/.cache"
    )
    [[ -n ${LANG:-} ]] && _out+=("LANG=$LANG")
    [[ -n ${LC_ALL:-} ]] && _out+=("LC_ALL=$LC_ALL")
    if [[ -n ${TARGET_UID:-} && -S /run/user/$TARGET_UID/bus ]]; then
        _out+=(
            XDG_RUNTIME_DIR="/run/user/$TARGET_UID"
            DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$TARGET_UID/bus"
        )
    fi
}

_user_build_cmd() {
    # _user_build_cmd <nameref-array> <args...>
    local -n _cmd=$1
    shift
    local -a env_args=()
    target_user_env_args env_args
    _cmd=()
    if [[ $EUID -eq 0 ]]; then
        _cmd=(runuser -u "$TARGET_USER" -- env -i "${env_args[@]}")
    else
        _cmd=(env -i "${env_args[@]}")
    fi
    if [[ $USER_RUN_DBUS == 1 && ( -z ${TARGET_UID:-} || ! -S /run/user/$TARGET_UID/bus ) ]]; then
        _cmd+=(dbus-run-session --)
    fi
    _cmd+=("$@")
}

_require_target_context() {
    local caller=$1
    [[ -n ${TARGET_USER:-} && -n ${TARGET_HOME:-} ]] \
        || die "${caller}: target user context is not initialized"
}

run_as_user() {
    if (( DRY_RUN )); then
        info "[dry-run] would run as ${TARGET_USER}: $*"
        _log_write "DRYRUN(user=${TARGET_USER}) $*"
        return 0
    fi
    _require_target_context run_as_user

    local -a cmd=()
    _user_build_cmd cmd "$@"
    _run_logged_impl 0 "Command failed as ${TARGET_USER}: " "$*" "${cmd[@]}"
    _log_write "USER  ${TARGET_USER}: $*"
}

run_as_user_try() {
    # Best-effort target-user command: warns and returns the command's real
    # status instead of terminating the script. Callers under `set -e` must
    # handle a nonzero return (`|| warn ...` / `if ! ...`).
    if (( DRY_RUN )); then
        info "[dry-run] would run as ${TARGET_USER} (failure ignored): $*"
        _log_write "DRYRUN(user=${TARGET_USER},try) $*"
        return 0
    fi
    _require_target_context run_as_user_try

    local -a cmd=()
    local rc=0
    _user_build_cmd cmd "$@"
    _run_logged_impl 1 "Command failed as ${TARGET_USER}: " "$*" "${cmd[@]}" || rc=$?
    if (( rc == 0 )); then
        _log_write "USER  ${TARGET_USER}: $*"
    fi
    return "$rc"
}

run_as_user_capture() {
    # Read-only target-user query (still runs under --dry-run so verification
    # can inspect live values). Output only; stderr discarded; returns status.
    _require_target_context run_as_user_capture
    local -a cmd=()
    _user_build_cmd cmd "$@"
    "${cmd[@]}" 2>/dev/null
}

load_target_user_vars() {
    # Populate and validate home/group/uid for an already-selected TARGET_USER.
    [[ -n ${TARGET_USER:-} ]] || die "load_target_user_vars: TARGET_USER is not set"
    local home group uid
    home=$(getent passwd "$TARGET_USER" | cut -d: -f6 || true)
    group=$(id -gn "$TARGET_USER" 2>/dev/null || true)
    uid=$(id -u "$TARGET_USER" 2>/dev/null || true)
    [[ -n $home && $home == /* && $home != / ]] \
        || die "Invalid home directory for ${TARGET_USER}: ${home:-missing}"
    [[ $uid =~ ^[0-9]+$ && $uid -ne 0 ]] \
        || die "Refusing to target UID ${uid:-unknown} (${TARGET_USER}); expected a non-root user."
    [[ -L $home ]] && die "Refusing symlinked home directory: $home"
    [[ -d $home ]] || die "Home directory not found for ${TARGET_USER}: $home"
    [[ -n $group ]] || die "Could not resolve primary group for ${TARGET_USER}"
    TARGET_HOME=$home
    TARGET_GROUP=$group
    TARGET_UID=$uid
}

install_user_from_stdin() {
    # install_user_from_stdin <dest> [mode] — root reads stdin into a private
    # 0600 staging file owned by the target user, then the target user installs
    # it (no root redirection into a user-controlled directory, no world-readable
    # temp leak, no symlink following, and cleanup happens even on failure).
    local dest=$1 mode=${2:-0644} tmp rc=0
    [[ $dest == /* ]] || die "install_user_from_stdin: destination must be absolute: $dest"
    [[ -L $dest ]] && die "Refusing to install through symlink: $dest"
    [[ ! -d $dest ]] || die "install_user_from_stdin: destination is a directory: $dest"
    assert_not_symlink_path "$dest"

    tmp=$(mktemp) || die "mktemp failed for $dest"
    if ! cat > "$tmp"; then
        rm -f "$tmp"
        die "Failed to stage content for $dest"
    fi
    if ! chmod 0600 "$tmp"; then
        rm -f "$tmp"
        die "Failed to secure staging file for $dest"
    fi
    if [[ $EUID -eq 0 ]]; then
        if ! chown "$TARGET_USER:$TARGET_GROUP" "$tmp"; then
            rm -f "$tmp"
            die "Failed to hand staging file to ${TARGET_USER} for $dest"
        fi
    fi
    run_as_user_try install -m "$mode" "$tmp" "$dest" || rc=$?
    rm -f "$tmp"
    (( rc == 0 )) || die "Failed to install $dest"
}

backup_user_file() {
    # backup_user_file <file> [suffix] — one-time backup as the target user,
    # symlink-safe. No-op when file is absent or the backup already exists.
    local file=$1 suffix=${2:-.orig-f45}
    local backup="${file}${suffix}"
    [[ $file == /* ]] || die "backup_user_file: path must be absolute: $file"
    [[ -L $file ]] && die "Refusing to back up symlink: $file"
    [[ -L $backup ]] && die "Refusing symlinked backup path: $backup"
    [[ -e $file && ! -e $backup ]] || return 0
    [[ -f $file ]] || die "Refusing to back up non-regular file: $file"
    assert_not_symlink_path "$file"
    run_as_user cp -a "$file" "$backup"
    info "Backed up: $file -> $backup"
}

install_user_file() {
    # install_user_file <src> <dest> [mode] [force] [label]
    # Idempotent user-file installer with one-time `.orig-f45` backup. Once a
    # backup exists, a modified destination is preserved unless force=1 (or the
    # global FORCE_DOTFILES=1 is set).
    local src=$1 dest=$2 mode=${3:-0644} force=${4:-${FORCE_DOTFILES:-0}} label=${5:-$2}
    local backup="${dest}.orig-f45"
    [[ -f $src && ! -L $src ]] || die "Source file not found or is a symlink: $src"
    [[ $dest == /* ]] || die "install_user_file: destination must be absolute: $dest"
    [[ -L $dest ]] && die "Refusing to install through symlink: $dest"
    [[ ! -d $dest ]] || die "install_user_file: destination is a directory: $dest"
    [[ ! -e $dest || -f $dest ]] || die "Destination exists and is not a regular file: $dest"

    if [[ -f $dest ]] && cmp -s "$src" "$dest"; then
        ok "$label already up to date."
        return 0
    fi
    [[ -L $backup ]] && die "Refusing symlinked backup path: $backup"
    if [[ -e $dest && -e $backup ]] && (( ! force )); then
        if (( DRY_RUN )); then
            info "[dry-run] would keep modified $label (backup $backup exists; pass --force-dotfiles/force to overwrite)"
        else
            warn "Keeping modified $label (backup $backup already exists; use --force-dotfiles/force to overwrite)."
        fi
        return 0
    fi

    if (( DRY_RUN )); then
        if [[ -e $dest && ! -e $backup ]]; then
            info "[dry-run] would back up $label -> $backup"
        fi
        info "[dry-run] would install $src -> $label"
        _log_write "DRYRUN install ${src} -> ${label}"
        return 0
    fi

    ensure_owned_dir "$(dirname "$dest")"
    backup_user_file "$dest"
    install_user_from_stdin "$dest" "$mode" < "$src"
    ok "Installed: $label"
}

ensure_owned_dir_as() {
    # ensure_owned_dir_as <user> <group> <dir...> — symlink-safe directory
    # creation/ownership. Never chowns recursively and never follows symlinks.
    local user=$1 group=$2
    shift 2
    local dir uid owner
    uid=$(id -u "$user") || die "Unknown user: $user"
    for dir in "$@"; do
        [[ $dir == /* ]] || die "ensure_owned_dir_as: path must be absolute: $dir"
        assert_not_symlink_path "$dir"
        if (( DRY_RUN )); then
            if [[ -d $dir ]]; then
                :
            elif [[ -e $dir ]]; then
                die "Path exists but is not a directory: $dir"
            else
                info "[dry-run] would create directory (${user}:${group}): $dir"
            fi
            continue
        fi
        if [[ -d $dir ]]; then
            owner=$(stat -c %u "$dir" 2>/dev/null || echo unknown)
            if [[ $owner == "$uid" ]]; then
                :
            elif [[ $owner == 0 && $EUID -eq 0 ]]; then
                # Repair a directory previously created by a root run, only for
                # the target user's own path and without following symlinks.
                chown -h "$user:$group" "$dir" || die "Failed to chown $dir"
            elif [[ $EUID -eq 0 ]]; then
                die "Refusing to take ownership of $dir (uid $owner, expected $user)"
            fi
        elif [[ -e $dir ]]; then
            die "Path exists but is not a directory: $dir"
        else
            if [[ $EUID -eq 0 ]]; then
                install -d -o "$user" -g "$group" "$dir" || die "Failed to create $dir"
            else
                mkdir -p "$dir" || die "Failed to create $dir"
            fi
        fi
    done
}

ensure_owned_dir() {
    [[ -n ${TARGET_USER:-} && -n ${TARGET_GROUP:-} ]] \
        || die "ensure_owned_dir: target user/group not initialized"
    ensure_owned_dir_as "$TARGET_USER" "$TARGET_GROUP" "$@"
}

user_in_group() {
    # user_in_group <user> <group> — true when the user is a member of group.
    local user=$1 group=$2
    id -nG "$user" 2>/dev/null | tr ' ' '\n' | grep -qxF "$group"
}

ensure_user_in_group() {
    # ensure_user_in_group <group> [missing-hint] — idempotent usermod -aG with
    # dry-run support. Returns 1 (warn, not fatal) when the group is missing.
    local group=$1 hint=${2:-}
    [[ -n ${TARGET_USER:-} ]] || die "ensure_user_in_group: target user is not initialized"
    if (( DRY_RUN )); then
        info "[dry-run] would add ${TARGET_USER} to group ${group} if the group exists"
        _log_write "DRYRUN usermod -aG ${group} ${TARGET_USER}"
        return 0
    fi
    if ! getent group "$group" >/dev/null 2>&1; then
        warn "Group '${group}' does not exist — skipped${hint:+ (${hint})}."
        return 1
    fi
    if user_in_group "$TARGET_USER" "$group"; then
        info "${TARGET_USER} is already in group ${group}."
        return 0
    fi
    run usermod -aG "$group" "$TARGET_USER"
    ok "Added ${TARGET_USER} to group ${group} (re-login required)."
}
