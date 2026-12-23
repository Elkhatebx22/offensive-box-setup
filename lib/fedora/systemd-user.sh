#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/systemd-user.sh — symlink-safe user systemd unit helpers
#  Requires TARGET_HOME / TARGET_USER / TARGET_GROUP (sourced by lib/fedora/common.sh).
# =============================================================================

ensure_user_systemd_tree() {
    ensure_owned_dir \
        "$TARGET_HOME/.config" \
        "$TARGET_HOME/.config/systemd" \
        "$TARGET_HOME/.config/systemd/user"
}

enable_user_unit() {
    # enable_user_unit <unit> <wants-target>
    local unit=$1 target=$2 wants_dir
    if [[ ! -d $TARGET_HOME || ! -f /usr/lib/systemd/user/$unit ]]; then
        warn "Cannot enable $unit (home or unit missing)."
        return 0
    fi
    if (( DRY_RUN )); then
        info "[dry-run] would enable user unit: $unit (via $target)"
        return 0
    fi
    ensure_user_systemd_tree
    wants_dir="$TARGET_HOME/.config/systemd/user/${target}.wants"
    ensure_owned_dir "$wants_dir"
    run_as_user ln -sfn "/usr/lib/systemd/user/${unit}" "$wants_dir/${unit}"
    ok "Enabled (user): ${unit} via ${target}"
}

write_user_dropin() {
    # write_user_dropin <unit> <filename> <content>
    local unit=$1 filename=$2 content=$3
    local dir="$TARGET_HOME/.config/systemd/user/${unit}.d"
    if (( DRY_RUN )); then
        info "[dry-run] would write user drop-in: ${dir}/${filename}"
        return 0
    fi
    ensure_user_systemd_tree
    ensure_owned_dir "$dir"
    install_user_from_stdin "$dir/$filename" 0644 <<< "$content"
    ok "Wrote user drop-in: ${dir}/${filename}"
}
