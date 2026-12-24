#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/local-apps.sh — helpers for manifests/fedora-local-apps.ini
#  (sourced by lib/fedora/common.sh; consumed by lib/fedora/audit.sh and Stage 14).
# =============================================================================

local_app_sections() {
    # local_app_sections <manifest> — section names in file order.
    local file=$1
    [[ -f $file ]] || return 0
    awk '
        { line=$0; sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line) }
        line ~ /^\[[^]]+\]$/ { name=line; sub(/^\[/, "", name); sub(/\]$/, "", name); print name }
    ' "$file"
}

local_app_get() {
    # local_app_get <manifest> <section> <key> — trimmed value (empty if missing).
    local file=$1 section=$2 key=$3
    [[ -f $file ]] || return 0
    awk -v want="[$section]" -v key="$key" '
        { line=$0; sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line) }
        line == "" || line ~ /^#/ { next }
        line ~ /^\[[^]]+\]$/ { in_section = (line == want); next }
        in_section {
            eq = index(line, "=")
            if (eq > 0) {
                k = substr(line, 1, eq - 1)
                v = substr(line, eq + 1)
                sub(/[[:space:]]+$/, "", k)
                sub(/^[[:space:]]+/, "", v)
                if (k == key) { print v; exit }
            }
        }
    ' "$file"
}

local_app_words() {
    # local_app_words <manifest> <section> <key> — one word per line.
    local_app_get "$1" "$2" "$3" | tr '[:space:],' '\n' | awk 'NF'
}

local_app_first_word() {
    # local_app_first_word <manifest> <section> <key> — first word of a value.
    local_app_words "$1" "$2" "$3" | awk 'NR == 1 { print; exit }'
}

local_app_owned_words() {
    # local_app_owned_words <manifest> <key> — values across all sections.
    local file=$1 key=$2 sec
    [[ -f $file ]] || return 0
    while IFS= read -r sec; do
        [[ -n $sec ]] || continue
        local_app_words "$file" "$sec" "$key"
    done < <(local_app_sections "$file")
}

local_apps_validate_manifest() {
    # local_apps_validate_manifest <manifest>
    # Reject ownership-only sections and unpinned downloads: every app section
    # must declare version, at least one SHA-256 pin, key=value lines, and a
    # matching <prefix>_sha256 for every <prefix>_url. [deps] holds plain RPM
    # package names only.
    local file=$1 sec line key val has_sha expected_sha found
    local -a keys=() errors=()
    [[ -f $file ]] || { echo "local-apps manifest not found: $file" >&2; return 1; }
    while IFS= read -r sec; do
        [[ -n $sec ]] || continue
        if [[ $sec == deps ]]; then
            while IFS= read -r line; do
                [[ -n $line ]] || continue
                if [[ $line == *=* ]]; then
                    errors+=("[$sec] must contain plain package names, not key=value fields")
                elif [[ ! $line =~ ^[A-Za-z0-9._+-]+$ ]]; then
                    errors+=("[$sec] invalid RPM package name: $line")
                fi
            done < <(awk -v want="[$sec]" '
                { line=$0; sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line) }
                line == "" || line ~ /^#/ { next }
                line ~ /^\[[^]]+\]$/ { in_section = (line == want); next }
                in_section { print line }
            ' "$file")
            continue
        fi
        keys=()
        while IFS= read -r line; do
            [[ -n $line ]] || continue
            if [[ $line != *=* ]]; then
                errors+=("[$sec] line must be key=value: $line")
                continue
            fi
            key=${line%%=*}
            key=${key%"${key##*[![:space:]]}"}
            val=${line#*=}
            val=${val#"${val%%[![:space:]]*}"}
            val=${val%"${val##*[![:space:]]}"}
            if [[ -z $key ]]; then
                errors+=("[$sec] empty key in line: $line")
                continue
            fi
            keys+=("$key")
            if [[ $key == sha256 || $key == *_sha256 ]] \
                && [[ ! $val =~ ^[0-9a-f]{64}$ ]]; then
                errors+=("[$sec] $key must be a 64-char lowercase SHA-256")
            fi
        done < <(awk -v want="[$sec]" '
            { line=$0; sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line) }
            line == "" || line ~ /^#/ { next }
            line ~ /^\[[^]]+\]$/ { in_section = (line == want); next }
            in_section { print line }
        ' "$file")
        if [[ -z $(local_app_get "$file" "$sec" version) ]]; then
            errors+=("[$sec] missing version (ownership-only sections are not allowed)")
        fi
        has_sha=0
        for key in "${keys[@]}"; do
            if [[ $key == sha256 || $key == *_sha256 ]]; then
                has_sha=1
                break
            fi
        done
        if (( ! has_sha )); then
            errors+=("[$sec] missing SHA-256 pin")
        fi
        for key in "${keys[@]}"; do
            [[ $key == url || $key == *_url ]] || continue
            if [[ $key == url ]]; then
                expected_sha=sha256
            else
                expected_sha=${key%_url}_sha256
            fi
            found=0
            for val in "${keys[@]}"; do
                if [[ $val == "$expected_sha" ]]; then
                    found=1
                    break
                fi
            done
            if (( ! found )); then
                errors+=("[$sec] $key has no matching $expected_sha pin")
            fi
        done
    done < <(local_app_sections "$file")
    if (( ${#errors[@]} )); then
        printf 'Invalid manifest %s:\n' "$file" >&2
        printf '  - %s\n' "${errors[@]}" >&2
        return 1
    fi
    return 0
}
