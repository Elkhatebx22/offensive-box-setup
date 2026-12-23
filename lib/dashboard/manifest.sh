#!/usr/bin/env bash
# =============================================================================
#  lib/dashboard/manifest.sh — pure manifest, pin, and stamp helpers for
#  dashboard.sh (sourced; no side effects on source).
# =============================================================================
# shellcheck shell=bash

os_release_field() {
    local key=$1 file="${OS_RELEASE_FILE:-/etc/os-release}"
    [[ -r $file ]] || return 0
    awk -F= -v key="$key" '
        $1 == key {
            val = substr($0, index($0, "=") + 1)
            gsub(/^"|"$/, "", val)
            print val
            exit
        }
    ' "$file"
}

manifest_block() {
    # manifest_block <file> [legacy-id] — print all lines (legacy id ignored).
    local file=$1
    [[ -f $file ]] || return 0
    awk '!/^```/ { print }' "$file"
}

manifest_section() {
    # manifest_section <file> <section> — accepts legacy <file> <id> <section>.
    local file=$1 section
    if (( $# >= 3 )); then
        section=$3
    else
        section=$2
    fi
    [[ -f $file ]] || return 0
    awk -v want="[$section]" '
        {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            sub(/[[:space:]]+$/, "", line)
        }
        line == "" || line ~ /^#/ { next }
        line ~ /^\[[^]]+\]$/ { in_section = (line == want); next }
        in_section { print line }
    ' "$file"
}

get_manifest_pin() {
    # get_manifest_pin <file> <key> — accepts legacy <file> <id> <key>.
    local file=$1 key
    if (( $# >= 3 )); then
        key=$3
    else
        key=$2
    fi
    manifest_block "$file" | awk -v key="$key" '
        {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            sub(/[[:space:]]+$/, "", line)
        }
        index(line, key "=") == 1 { print substr(line, length(key) + 2); exit }
    '
}

script_constant() {
    local script=$1 name=$2
    [[ -f $script && ! -L $script ]] || return 0
    awk -v name="$name" '
        index($0, name "=\"") == 1 {
            val = substr($0, length(name) + 3)
            sub(/"$/, "", val)
            if (val != "") { print val; exit }
        }
    ' "$script"
}

stamp_key_matches() {
    local stamp=$1 key=$2
    [[ -n $key && -f $stamp && ! -L $stamp ]] || return 1
    [[ $(sed -n '1p' -- "$stamp" 2>/dev/null || true) == "$key" ]]
}

fedora_stamp_matches() {
    local stamp=$1 key=$2 file=${3:-} hash=""
    stamp_key_matches "$stamp" "$key" || return 1
    [[ -z $file ]] && return 0
    [[ -f $file && ! -L $file && -x $file ]] || return 1
    hash=$(sha256sum -- "$file" 2>/dev/null | awk '{print $1}')
    [[ -n $hash && $(sed -n '2p' -- "$stamp" 2>/dev/null || true) == "sha256=$hash" ]]
}

vps_stamp_matches() {
    local stamp=$1 key=$2 file=${3:-} hash=""
    stamp_key_matches "$stamp" "$key" || return 1
    [[ -z $file ]] && return 0
    [[ -f $file && ! -L $file ]] || return 1
    hash=$(sha256sum -- "$file" 2>/dev/null | awk '{print $1}')
    [[ -n $hash && $(sed -n '2p' -- "$stamp" 2>/dev/null || true) == "sha256 $hash" ]]
}
