#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/pins.sh — fail-closed pin/stamp helpers shared by installer stages
#  (sourced by lib/fedora/common.sh).
#
#  A stamp is a small two-line file owned by the target user:
#      <key>
#      sha256=<digest>       (optional, when a binary path is supplied)
#  Any missing, symlinked, or mismatched stamp makes the pin check fail.
# =============================================================================

stamp_matches() {
    # stamp_matches <stamp-file> <key> [executable-file]
    local stamp=$1 key=$2 file=${3:-}
    [[ -n $key ]] || return 1
    [[ -f $stamp && ! -L $stamp ]] || return 1
    [[ "$(sed -n '1p' "$stamp" 2>/dev/null || true)" == "$key" ]] || return 1
    if [[ -n $file ]]; then
        [[ -f $file && ! -L $file && -x $file ]] || return 1
        [[ "$(sed -n '2p' "$stamp" 2>/dev/null || true)" == "sha256=$(sha256_file "$file")" ]] || return 1
    fi
    return 0
}

write_stamp() {
    # write_stamp <stamp-file> <key> [executable-file]
    # Uses the private staging installer so the stamp is written atomically
    # enough for idempotence and never follows a symlink destination.
    local stamp=$1 key=$2 file=${3:-}
    [[ -n $key ]] || die "write_stamp: empty key for $stamp"
    if (( DRY_RUN )); then
        return 0
    fi
    ensure_owned_dir "$(dirname "$stamp")"
    local content="$key"
    if [[ -n $file ]]; then
        [[ -f $file && ! -L $file ]] || die "Cannot stamp missing/non-regular file: $file"
        content+=$'\n'"sha256=$(sha256_file "$file")"
    fi
    install_user_from_stdin "$stamp" 0644 <<< "$content"
}
