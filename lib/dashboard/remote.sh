#!/usr/bin/env bash
# =============================================================================
#  lib/dashboard/remote.sh — SSH connection and remote VPS scan/update helpers
#  for dashboard.sh. Credentials live in memory for the current connection
#  only; nothing is written to disk. (sourced)
# =============================================================================
# shellcheck shell=bash

REMOTE_VPS_HOST=""
REMOTE_VPS_PORT="22"
REMOTE_VPS_USER="root"
REMOTE_VPS_KEY=""
REMOTE_VPS_PASSWORD=""
REMOTE_VPS_SUDO_PASSWORD=""
REMOTE_VPS_NEED_SCAN=1
REMOTE_VPS_PAGE_DRAWN=0
REMOTE_VPS_SCAN_ERROR=""
declare -a REMOTE_VPS_SSH_ARGS=()

REMOTE_VPS_OS_ID=""
REMOTE_VPS_OS_ID_LIKE=""
REMOTE_VPS_OS_PRETTY=""
REMOTE_VPS_COMPAT_OK=0
REMOTE_VPS_COMPAT_TEXT=""
REMOTE_VPS_COMPAT_MARK=""
REMOTE_VPS_COMPAT_COLOR=""

declare -a REMOTE_VPS_APT_MISSING=()
REMOTE_VPS_APT_TOTAL=0
REMOTE_VPS_APT_INSTALLED=0
REMOTE_VPS_APT_ERROR=""

declare -a REMOTE_VPS_TOOL_MISSING=() REMOTE_VPS_TOOL_STAMP_MISMATCH=() REMOTE_VPS_TOOL_UNSTAMPED=()
REMOTE_VPS_TOOL_TOTAL=0
REMOTE_VPS_TOOL_PRESENT=0
REMOTE_VPS_TOOL_STAMPED=0

REMOTE_VPS_DATA_TOTAL=0
REMOTE_VPS_DATA_READY=0
declare -a REMOTE_VPS_DATA_MISSING=() REMOTE_VPS_DATA_STALE=()

REMOTE_VPS_RUNTIME_USER_OK=0
REMOTE_VPS_RUNTIME_PREFIX_OK=0

REMOTE_VPS_VERIFY_FILE=""
REMOTE_VPS_VERIFY_SUMMARY=""
REMOTE_VPS_VERIFY_STATUS="none"
REMOTE_VPS_VERIFY_PASS=0
REMOTE_VPS_VERIFY_FAIL=0
REMOTE_VPS_VERIFY_WARN=0

remote_vps_reset_scan() {
    REMOTE_VPS_OS_ID=""
    REMOTE_VPS_OS_ID_LIKE=""
    REMOTE_VPS_OS_PRETTY=""
    REMOTE_VPS_COMPAT_OK=0
    REMOTE_VPS_COMPAT_TEXT=""
    REMOTE_VPS_COMPAT_MARK=""
    REMOTE_VPS_COMPAT_COLOR=""
    REMOTE_VPS_APT_MISSING=()
    REMOTE_VPS_APT_TOTAL=0
    REMOTE_VPS_APT_INSTALLED=0
    REMOTE_VPS_APT_ERROR=""
    REMOTE_VPS_TOOL_MISSING=()
    REMOTE_VPS_TOOL_STAMP_MISMATCH=()
    REMOTE_VPS_TOOL_UNSTAMPED=()
    REMOTE_VPS_TOOL_TOTAL=0
    REMOTE_VPS_TOOL_PRESENT=0
    REMOTE_VPS_TOOL_STAMPED=0
    REMOTE_VPS_DATA_TOTAL=0
    REMOTE_VPS_DATA_READY=0
    REMOTE_VPS_DATA_MISSING=()
    REMOTE_VPS_DATA_STALE=()
    REMOTE_VPS_RUNTIME_USER_OK=0
    REMOTE_VPS_RUNTIME_PREFIX_OK=0
    REMOTE_VPS_VERIFY_FILE=""
    REMOTE_VPS_VERIFY_SUMMARY=""
    REMOTE_VPS_VERIFY_STATUS="none"
    REMOTE_VPS_VERIFY_PASS=0
    REMOTE_VPS_VERIFY_FAIL=0
    REMOTE_VPS_VERIFY_WARN=0
}

remote_vps_clear_credentials() {
    REMOTE_VPS_HOST=""
    REMOTE_VPS_PORT="22"
    REMOTE_VPS_USER="root"
    REMOTE_VPS_KEY=""
    REMOTE_VPS_PASSWORD=""
    REMOTE_VPS_SUDO_PASSWORD=""
    # shellcheck disable=SC2034  # shared with dashboard.sh
    REMOTE_VPS_NEED_SCAN=1
    # shellcheck disable=SC2034  # shared with dashboard.sh
    REMOTE_VPS_PAGE_DRAWN=0
    REMOTE_VPS_SCAN_ERROR=""
    remote_vps_reset_scan
}

remote_vps_valid_host() {
    local host=$1
    [[ -n $host && $host != -* ]] || return 1
    [[ $host =~ ^[A-Za-z0-9._:%-]+$ ]] && return 0
    [[ $host =~ ^\[[0-9A-Fa-f:.]+\]$ ]]
}

remote_vps_valid_port() {
    local port=$1
    [[ $port =~ ^[0-9]+$ ]] || return 1
    (( 10#$port >= 1 && 10#$port <= 65535 ))
}

remote_vps_valid_user() {
    local user=$1
    [[ $user =~ ^[A-Za-z_][A-Za-z0-9._-]*$ ]]
}

remote_vps_expand_key_path() {
    local path=$1 home=${TARGET_HOME:-$HOME}
    case $path in
        \~) printf '%s' "$home" ;;
        \~/*) printf '%s/%s' "$home" "${path#\~/}" ;;
        *) printf '%s' "$path" ;;
    esac
}

prompt_remote_vps_credentials() {
    local host port user key password sudo_password
    host=$(ui_prompt "Server address (hostname or IP)" "") || return 1
    if ! remote_vps_valid_host "$host"; then
        ui_note "That server address is not valid. Enter a hostname such as vps.example.com, or an IP address."
        return 1
    fi
    port=$(ui_prompt "SSH port" "22") || return 1
    if ! remote_vps_valid_port "$port"; then
        ui_note "That port is not valid. Enter a number from 1 to 65535 (22 is the default)."
        return 1
    fi
    user=$(ui_prompt "Login user (root or an account that can use sudo)" "root") || return 1
    if ! remote_vps_valid_user "$user"; then
        ui_note "That username is not valid. Use letters, numbers, dots, dashes, or underscores, starting with a letter or underscore."
        return 1
    fi
    key=$(ui_prompt "Private key file path (leave blank to use ssh-agent or a password)" "") || return 1
    if [[ -n $key ]]; then
        key=$(remote_vps_expand_key_path "$key")
        if [[ ! -f $key || ! -r $key ]]; then
            ui_note "Cannot read that private key file: $key. Check the path and file permissions."
            return 1
        fi
    fi
    password=""
    if [[ -z $key ]]; then
        password=$(ui_prompt "SSH password (leave blank to use ssh-agent)" "" secret) || return 1
    fi
    sudo_password=""
    if [[ $user != root ]]; then
        sudo_password=$(ui_prompt "Sudo password on the server (leave blank if this account does not need one)" "" secret) || return 1
    fi
    REMOTE_VPS_HOST=$host
    REMOTE_VPS_PORT=$port
    REMOTE_VPS_USER=$user
    REMOTE_VPS_KEY=$key
    REMOTE_VPS_PASSWORD=$password
    REMOTE_VPS_SUDO_PASSWORD=$sudo_password
    return 0
}

remote_vps_target() {
    printf '%s@%s' "$REMOTE_VPS_USER" "$REMOTE_VPS_HOST"
}

remote_vps_build_ssh_args() {
    REMOTE_VPS_SSH_ARGS=(
        -p "$REMOTE_VPS_PORT"
        -o ConnectTimeout=10
        -o StrictHostKeyChecking=accept-new
        -o NumberOfPasswordPrompts=1
        -o LogLevel=ERROR
    )
    if [[ -n $REMOTE_VPS_KEY ]]; then
        REMOTE_VPS_SSH_ARGS+=(
            -i "$REMOTE_VPS_KEY"
            -o IdentitiesOnly=yes
            -o PreferredAuthentications=publickey
        )
    elif [[ -n $REMOTE_VPS_PASSWORD ]]; then
        REMOTE_VPS_SSH_ARGS+=(
            -o PubkeyAuthentication=no
            -o "PreferredAuthentications=password,keyboard-interactive"
        )
    fi
}

remote_vps_run_with_askpass() {
    local dir rc=0
    dir=$(mktemp -d "${TMPDIR:-/tmp}/dashboard-askpass.XXXXXX") || return 1
    chmod 700 "$dir"
    printf '#!/bin/sh\nprintf "%%s\\n" "$DASHBOARD_ASKPASS_PASSWORD"\n' > "$dir/askpass.sh"
    chmod 700 "$dir/askpass.sh"
    DASHBOARD_ASKPASS_PASSWORD="$REMOTE_VPS_PASSWORD" \
        DISPLAY="${DISPLAY:-:0}" \
        SSH_ASKPASS="$dir/askpass.sh" \
        SSH_ASKPASS_REQUIRE=force \
        "$@" || rc=$?
    rm -rf -- "$dir"
    return "$rc"
}

remote_vps_ssh() {
    remote_vps_build_ssh_args
    local target
    target=$(remote_vps_target)
    if [[ -n $REMOTE_VPS_PASSWORD ]]; then
        remote_vps_run_with_askpass ssh "${REMOTE_VPS_SSH_ARGS[@]}" "$target" "$@"
    else
        ssh "${REMOTE_VPS_SSH_ARGS[@]}" "$target" "$@"
    fi
}

remote_vps_wrap_command() {
    local b64=$1 inner
    inner="printf %s $b64 | base64 -d | bash"
    if [[ $REMOTE_VPS_USER == root ]]; then
        printf '%s' "$inner"
    elif [[ -n $REMOTE_VPS_SUDO_PASSWORD ]]; then
        printf "sudo -S -p '' bash -c '%s'" "$inner"
    else
        printf "sudo -n bash -c '%s'" "$inner"
    fi
}

remote_vps_exec_capture() {
    local script=$1 b64 remote_cmd
    b64=$(printf '%s' "$script" | base64 -w0)
    remote_cmd=$(remote_vps_wrap_command "$b64")
    if [[ $REMOTE_VPS_USER != root && -n $REMOTE_VPS_SUDO_PASSWORD ]]; then
        printf '%s\n' "$REMOTE_VPS_SUDO_PASSWORD" | remote_vps_ssh "$remote_cmd"
    else
        remote_vps_ssh "$remote_cmd" </dev/null
    fi
}

remote_vps_exec_stream() {
    local script=$1 b64 remote_cmd
    b64=$(printf '%s' "$script" | base64 -w0)
    remote_cmd=$(remote_vps_wrap_command "$b64")
    if [[ $REMOTE_VPS_USER != root && -n $REMOTE_VPS_SUDO_PASSWORD ]]; then
        printf '%s\n' "$REMOTE_VPS_SUDO_PASSWORD" | remote_vps_ssh "$remote_cmd"
    else
        remote_vps_ssh "$remote_cmd"
    fi
}

remote_sh_quote() {
    local value=$1
    printf "'%s'" "${value//\'/\'\\\'\'}"
}

remote_vps_build_scan_script() {
    local -a apt_packages=() tool_names=() tool_keys=()
    local line name type version src entry deps workdir key item

    while IFS= read -r line; do
        [[ -n $line ]] && apt_packages+=("$line")
    done < <(manifest_block "$VPS_MANIFEST" | awk '
        {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            sub(/[[:space:]]+$/, "", line)
        }
        line == "" || line ~ /^#/ { next }
        index(line, "\t") > 0 || index(line, "=") > 0 { next }
        { print line }
    ')

    while IFS=$'\t' read -r name type version src entry deps _ workdir _; do
        [[ -z ${name:-} || $name == \#* || -z ${type:-} ]] && continue
        tool_names+=("$name")
        key=""
        if key=$(vps_expected_stamp_key \
            "$name" "$type" "$version" "$src" "$entry" "$deps" "$workdir"); then
            tool_keys+=("$key")
        else
            tool_keys+=("")
        fi
    done < <(manifest_block "$VPS_MANIFEST")

    printf 'APT_PACKAGES=('
    for item in "${apt_packages[@]}"; do
        printf ' %s' "$(remote_sh_quote "$item")"
    done
    printf ' )\n'
    printf 'TOOL_NAMES=('
    for item in "${tool_names[@]}"; do
        printf ' %s' "$(remote_sh_quote "$item")"
    done
    printf ' )\n'
    printf 'TOOL_KEYS=('
    for item in "${tool_keys[@]}"; do
        printf ' %s' "$(remote_sh_quote "$item")"
    done
    printf ' )\n'
    printf 'SEC_TAG=%s\n' "$(remote_sh_quote "${VPS_PINS[SECLISTS_TAG]:-}")"
    printf 'SEC_REF=%s\n' "$(remote_sh_quote "${VPS_PINS[SECLISTS_REF]:-}")"
    printf 'ASSET_TAG=%s\n' "$(remote_sh_quote "${VPS_PINS[ASSETNOTE_TAG]:-}")"
    printf 'ASSET_URLS=( %s %s %s )\n' \
        "$(remote_sh_quote "${VPS_PINS[ASSETNOTE_APIROUTES_URL]:-}")" \
        "$(remote_sh_quote "${VPS_PINS[ASSETNOTE_PARAMS_URL]:-}")" \
        "$(remote_sh_quote "${VPS_PINS[ASSETNOTE_PHP_URL]:-}")"
    printf 'ASSET_SHAS=( %s %s %s )\n' \
        "$(remote_sh_quote "${VPS_PINS[ASSETNOTE_APIROUTES_SHA256]:-}")" \
        "$(remote_sh_quote "${VPS_PINS[ASSETNOTE_PARAMS_SHA256]:-}")" \
        "$(remote_sh_quote "${VPS_PINS[ASSETNOTE_PHP_SHA256]:-}")"
    printf 'GF_REF=%s\n' "$(remote_sh_quote "${VPS_PINS[GF_REF]:-}")"
    printf 'MASSDNS_REF=%s\n' "$(remote_sh_quote "${VPS_PINS[MASSDNS_REF]:-}")"
    printf 'RESOLVERS_SHA=%s\n' "$(remote_sh_quote "${VPS_PINS[RESOLVERS_SHA256]:-}")"
    printf 'NUCLEI_TAG=%s\n' "$(remote_sh_quote "${VPS_PINS[NUCLEI_TEMPLATES_TAG]:-}")"
    printf 'NUCLEI_SHA=%s\n' "$(remote_sh_quote "${VPS_PINS[NUCLEI_TEMPLATES_SHA256]:-}")"

    cat <<'EOF'
set -u
PREFIX=/opt/vps-hunting
STAMP_DIR=/var/lib/vps-hunting/stamps
HUNTER_USER=hunter
HUNTER_HOME=/home/hunter

os_field() {
    awk -F= -v key="$1" '
        $1 == key {
            val = substr($0, index($0, "=") + 1)
            gsub(/^"|"$/, "", val)
            print val
            exit
        }
    ' /etc/os-release 2>/dev/null
}
printf 'OS_ID\t%s\n' "$(os_field ID)"
printf 'OS_ID_LIKE\t%s\n' "$(os_field ID_LIKE)"
printf 'OS_VERSION_ID\t%s\n' "$(os_field VERSION_ID)"
printf 'OS_PRETTY\t%s\n' "$(os_field PRETTY_NAME)"
printf 'ARCH\t%s\n' "$(uname -m 2>/dev/null || printf unknown)"

if command -v dpkg-query >/dev/null 2>&1; then
    if (( ${#APT_PACKAGES[@]} == 0 )); then
        printf 'APT_ERROR\tno package list entries were found in the project manifest\n'
    else
        declare -A _installed=()
        while IFS=$'\t' read -r pkg status; do
            [[ -n ${pkg:-} && ${status:-} == "install ok installed" ]] && _installed["$pkg"]=1
        done < <(dpkg-query -W -f='${Package}\t${Status}\n' 2>/dev/null || true)
        for pkg in "${APT_PACKAGES[@]}"; do
            if [[ -n ${_installed[$pkg]:-} ]]; then
                printf 'APT\t%s\tinstalled\n' "$pkg"
            else
                printf 'APT\t%s\tmissing\n' "$pkg"
            fi
        done
    fi
else
    printf 'APT_ERROR\tthe dpkg-query command is not available on this server\n'
fi

for i in "${!TOOL_NAMES[@]}"; do
    name=${TOOL_NAMES[$i]}
    key=${TOOL_KEYS[$i]:-}
    bin="/usr/local/bin/$name"
    stamp="$STAMP_DIR/$name"
    if [[ ! -x $bin ]]; then
        printf 'TOOL\t%s\tmissing\n' "$name"
        continue
    fi
    if [[ -z $key ]]; then
        printf 'TOOL\t%s\tmismatch\n' "$name"
        continue
    fi
    if [[ ! -f $stamp || -L $stamp ]]; then
        printf 'TOOL\t%s\tunstamped\n' "$name"
        continue
    fi
    first=$(sed -n '1p' -- "$stamp" 2>/dev/null || true)
    hash=$(sha256sum -- "$bin" 2>/dev/null | awk '{print $1}')
    second=$(sed -n '2p' -- "$stamp" 2>/dev/null || true)
    if [[ $first == "$key" && -n $hash && $second == "sha256 $hash" ]]; then
        printf 'TOOL\t%s\tverified\n' "$name"
    else
        printf 'TOOL\t%s\tmismatch\n' "$name"
    fi
done

stamp_key_matches() {
    local stamp=$1 key=$2
    [[ -n $key && -f $stamp && ! -L $stamp ]] || return 1
    [[ $(sed -n '1p' -- "$stamp" 2>/dev/null || true) == "$key" ]]
}

vps_stamp_matches() {
    local stamp=$1 key=$2 file=${3:-} hash=""
    stamp_key_matches "$stamp" "$key" || return 1
    [[ -z $file ]] && return 0
    [[ -f $file && ! -L $file ]] || return 1
    hash=$(sha256sum -- "$file" 2>/dev/null | awk '{print $1}')
    [[ -n $hash && $(sed -n '2p' -- "$stamp" 2>/dev/null || true) == "sha256 $hash" ]]
}

record_data() {
    local label=$1 stamp_name=$2 key=$3 present=$4 artifact=${5:-}
    if (( ! present )); then
        printf 'DATA\t%s\tmissing\n' "$label"
        return 0
    fi
    if vps_stamp_matches "$STAMP_DIR/$stamp_name" "$key" "$artifact"; then
        printf 'DATA\t%s\tready\n' "$label"
    else
        printf 'DATA\t%s\tstale\n' "$label"
    fi
}

key=""
if [[ -n $SEC_TAG && -n $SEC_REF ]]; then
    key="seclists|$SEC_TAG|$SEC_REF"
fi
dir="$PREFIX/wordlists/SecLists"
present=0
if [[ -n $key && -d $dir/Discovery/Web-Content && -d $dir/Discovery/DNS \
    && -d $dir/Fuzzing && -d $dir/Passwords/Common-Credentials \
    && ! -L $dir ]] && command -v git >/dev/null 2>&1 \
    && [[ "$(git -c safe.directory="$dir" -c core.fsmonitor=false \
            -C "$dir" rev-parse HEAD 2>/dev/null || true)" == "$SEC_REF" ]]; then
    present=1
fi
record_data "SecLists" "SecLists" "$key" "$present"

dir="$PREFIX/wordlists/Assetnote"
asset_ok=1
asset_count=0
[[ -d $dir && ! -L $dir ]] || asset_ok=0
for i in 0 1 2; do
    url=${ASSET_URLS[$i]:-}
    sha=${ASSET_SHAS[$i]:-}
    if [[ -z $url || -z $sha ]]; then
        asset_ok=0
        continue
    fi
    asset_count=$((asset_count + 1))
    file="$dir/${url##*/}"
    if (( asset_ok == 0 )); then
        continue
    fi
    if [[ ! -f $file || -L $file || ! -s $file ]] \
        || [[ "$(sha256sum -- "$file" 2>/dev/null | awk '{print $1}')" != "$sha" ]]; then
        asset_ok=0
    fi
done
present=0
key=""
if [[ -n $ASSET_TAG ]] && (( asset_count == 3 && asset_ok == 1 )); then
    present=1
    key="assetnote|$ASSET_TAG|${ASSET_URLS[0]}|${ASSET_SHAS[0]}|${ASSET_URLS[1]}|${ASSET_SHAS[1]}|${ASSET_URLS[2]}|${ASSET_SHAS[2]}"
fi
record_data "Assetnote wordlists" "assetnote-wordlists" "$key" "$present"

key=""
if [[ -n $GF_REF ]]; then
    key="gf|$GF_REF"
fi
dir="$PREFIX/config/gf"
link="$HUNTER_HOME/.gf"
present=0
if [[ -n $key && -d $dir && ! -L $dir && -L $link \
    && "$(readlink "$link" 2>/dev/null || true)" == "$dir" \
    && -n "$(find "$dir" -maxdepth 1 -type f -name '*.json' -print -quit 2>/dev/null || true)" ]]; then
    present=1
fi
record_data "gf patterns" "gf-patterns" "$key" "$present"

dir="$PREFIX/config/resolvers.txt"
key=""
if [[ -n $MASSDNS_REF && -n $RESOLVERS_SHA ]]; then
    key="resolvers|$MASSDNS_REF|$RESOLVERS_SHA"
fi
present=0
if [[ -n $key && -f $dir && ! -L $dir && -s $dir ]] \
    && [[ "$(sha256sum -- "$dir" 2>/dev/null | awk '{print $1}')" == "$RESOLVERS_SHA" ]]; then
    present=1
fi
record_data "resolvers.txt" "resolvers" "$key" "$present" "$dir"

key=""
if [[ -n $NUCLEI_TAG && -n $NUCLEI_SHA ]]; then
    key="nuclei-templates|$NUCLEI_TAG|$NUCLEI_SHA"
fi
dir="$PREFIX/nuclei-templates"
link="$HUNTER_HOME/nuclei-templates"
found=""
if [[ -n $key && -d $dir && ! -L $dir ]]; then
    found=$(find "$dir" -type f \( -name '*.yaml' -o -name '*.yml' \) -print -quit 2>/dev/null || true)
fi
present=0
if [[ -n $found && -L $link \
    && "$(readlink "$link" 2>/dev/null || true)" == "$dir" ]]; then
    present=1
fi
record_data "nuclei templates" "nuclei-templates" "$key" "$present"

if id -u "$HUNTER_USER" >/dev/null 2>&1; then
    printf 'RUNTIME_USER\tpresent\n'
else
    printf 'RUNTIME_USER\tmissing\n'
fi
if [[ -d $PREFIX ]]; then
    printf 'RUNTIME_PREFIX\tpresent\n'
else
    printf 'RUNTIME_PREFIX\tmissing\n'
fi

verify_file=$( {
    for verify_dir in /var/log/vps-hunting/verify "$HUNTER_HOME/.local/state/vps-hunting/logs/verify"; do
        [[ -d $verify_dir ]] || continue
        find "$verify_dir" -maxdepth 1 -type f -name '*.log' \
            -printf '%T@\t%p\n' 2>/dev/null || true
    done
} | sort -t $'\t' -k1,1nr | head -n 1 | cut -f2- || true )
if [[ -n $verify_file && -r $verify_file ]]; then
    printf 'VERIFY_FILE\t%s\n' "$verify_file"
    verify_line=$(grep -E 'Summary:[[:space:]]*PASS=[0-9]+' "$verify_file" | tail -n 1 || true)
    if [[ $verify_line == *Summary:* ]]; then
        verify_line=${verify_line#*Summary: }
        verify_stripped=$(printf '%s\n' "$verify_line" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
        if [[ $verify_stripped =~ ^PASS=[0-9]+[[:space:]]+FAIL=[0-9]+[[:space:]]+WARN=[0-9]+ ]]; then
            printf 'VERIFY_SUMMARY\t%s\n' "$verify_stripped"
        fi
    fi
fi
EOF
}

remote_vps_build_verify_script() {
    cat <<'EOF'
set -euo pipefail
verify=/var/lib/vps-hunting/installer/install-vps.sh
if [[ ! -f $verify || -L $verify || ! -r $verify ]]; then
    printf 'error: the saved VPS setup script is missing on this server. Install or repair the VPS security toolset first.\n' >&2
    exit 1
fi
if ! command -v runuser >/dev/null 2>&1; then
    printf 'error: the runuser command is not available on this server, so the check cannot switch to the restricted hunter user.\n' >&2
    exit 1
fi
if ! id -u hunter >/dev/null 2>&1; then
    printf "error: the restricted user 'hunter' does not exist on this server. Install or repair the VPS security toolset first.\n" >&2
    exit 1
fi
hunter_home=$(getent passwd hunter | cut -d: -f6 || true)
if [[ -z $hunter_home || ! -d $hunter_home ]]; then
    printf "error: the home folder for user 'hunter' is missing on this server.\n" >&2
    exit 1
fi
exec runuser -u hunter -- env -i \
    "HOME=$hunter_home" \
    "USER=hunter" \
    "LOGNAME=hunter" \
    "PATH=/usr/local/bin:/usr/local/go/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin" \
    "LANG=C.UTF-8" \
    "LC_ALL=C.UTF-8" \
    bash --noprofile --norc "$verify" --verify
EOF
}

remote_vps_os_supported() {
    # remote_vps_os_supported <ID> <ID_LIKE> — Debian/Ubuntu or derivative.
    local id=${1:-} like=${2:-} token
    local -a like_tokens=()
    id=${id,,}
    like=${like,,}
    case $id in
        debian|ubuntu) return 0 ;;
    esac
    read -r -a like_tokens <<< "$like"
    for token in "${like_tokens[@]}"; do
        case $token in
            debian|ubuntu) return 0 ;;
        esac
    done
    return 1
}

remote_vps_build_update_script() {
    cat <<'EOF'
set -euo pipefail
if [[ ! -r /etc/os-release ]]; then
    printf 'error: cannot identify the operating system on this server (/etc/os-release is missing).\n' >&2
    exit 1
fi
. /etc/os-release
EOF
    declare -f remote_vps_os_supported
    cat <<'EOF'
if ! remote_vps_os_supported "${ID:-}" "${ID_LIKE:-}"; then
    printf "error: this server runs '%s', which is not supported here. Remote updates need Debian or Ubuntu.\n" "${ID:-unknown}" >&2
    exit 1
fi
export DEBIAN_FRONTEND=noninteractive
printf '==> Refreshing package lists (apt-get update)\n'
apt-get update
printf '==> Installing available updates (apt-get -y upgrade)\n'
apt-get -y upgrade \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold
printf 'VPS updates finished.\n'
EOF
}

remote_vps_build_update_preview_script() {
    cat <<'EOF'
set -euo pipefail
if [[ ! -r /etc/os-release ]]; then
    printf 'error: cannot identify the operating system on this server (/etc/os-release is missing).\n' >&2
    exit 1
fi
. /etc/os-release
EOF
    declare -f remote_vps_os_supported
    cat <<'EOF'
if ! remote_vps_os_supported "${ID:-}" "${ID_LIKE:-}"; then
    printf "error: this server runs '%s', which is not supported here. Remote updates need Debian or Ubuntu.\n" "${ID:-unknown}" >&2
    exit 1
fi
printf '==> Checking available upgrades (read-only simulation; package lists are not refreshed)\n'
sim_rc=0
sim=$(LC_ALL=C apt-get -s upgrade 2>&1) || sim_rc=$?
if (( sim_rc != 0 )); then
    printf 'error: could not check available upgrades (apt-get -s upgrade exited %d).\n' "$sim_rc" >&2
    printf '%s\n' "$sim" >&2
    exit "$sim_rc"
fi
inst_lines=$(printf '%s\n' "$sim" | sed -n '/^Inst /p')
if [[ -n $inst_lines ]]; then
    printf 'Packages that would be upgraded:\n'
    printf '%s\n' "$inst_lines" | sed 's/^Inst /  /'
else
    printf 'No package upgrades are pending in the current package lists.\n'
fi
printf 'Preview complete: no changes were made. Use "Install updates" to refresh package lists and upgrade.\n'
EOF
}

remote_vps_set_compat() {
    REMOTE_VPS_COMPAT_OK=0
    if remote_vps_os_supported "$REMOTE_VPS_OS_ID" "$REMOTE_VPS_OS_ID_LIKE"; then
        REMOTE_VPS_COMPAT_OK=1
    fi
    if (( REMOTE_VPS_COMPAT_OK )); then
        REMOTE_VPS_COMPAT_TEXT="Debian/Ubuntu"
        REMOTE_VPS_COMPAT_MARK=$UI_MARK_OK
        REMOTE_VPS_COMPAT_COLOR=$C_GREEN
    else
        REMOTE_VPS_COMPAT_TEXT="${REMOTE_VPS_OS_PRETTY:-Unsupported system} · actions unavailable"
        REMOTE_VPS_COMPAT_MARK=$UI_MARK_FAIL
        REMOTE_VPS_COMPAT_COLOR=$C_RED
    fi
}

format_remote_vps_verify_summary() {
    local text="${REMOTE_VPS_VERIFY_PASS} passed · ${REMOTE_VPS_VERIFY_FAIL} failed"
    if (( REMOTE_VPS_VERIFY_WARN == 1 )); then
        text+=" · 1 warning"
    elif (( REMOTE_VPS_VERIFY_WARN > 1 )); then
        text+=" · ${REMOTE_VPS_VERIFY_WARN} warnings"
    fi
    printf '%s' "$text"
}

refresh_remote_vps_scan() {
    local script err_file rc=0 out err key a b
    remote_vps_reset_scan
    REMOTE_VPS_SCAN_ERROR=""
    script=$(remote_vps_build_scan_script)
    err_file=$(mktemp "${TMPDIR:-/tmp}/dashboard-remote-scan.XXXXXX") || {
        REMOTE_VPS_SCAN_ERROR="Could not create a temporary file to read the server status."
        return 1
    }
    out=$(remote_vps_exec_capture "$script" 2>"$err_file") || rc=$?
    if (( rc != 0 )); then
        err=$(head -n 1 "$err_file" 2>/dev/null || true)
        rm -f -- "$err_file"
        if (( rc == 255 )); then
            REMOTE_VPS_SCAN_ERROR="Could not connect over SSH${err:+: $err}"
        else
            REMOTE_VPS_SCAN_ERROR="Connected to the server, but could not read its status (exit ${rc})${err:+: $err}"
        fi
        return 1
    fi
    rm -f -- "$err_file"

    while IFS=$'\t' read -r key a b; do
        case $key in
            OS_ID) REMOTE_VPS_OS_ID=$a ;;
            OS_ID_LIKE) REMOTE_VPS_OS_ID_LIKE=$a ;;
            OS_PRETTY) REMOTE_VPS_OS_PRETTY=$a ;;
            APT)
                REMOTE_VPS_APT_TOTAL=$((REMOTE_VPS_APT_TOTAL + 1))
                if [[ $b == installed ]]; then
                    REMOTE_VPS_APT_INSTALLED=$((REMOTE_VPS_APT_INSTALLED + 1))
                else
                    REMOTE_VPS_APT_MISSING+=("$a")
                fi
                ;;
            APT_ERROR) REMOTE_VPS_APT_ERROR=$a ;;
            TOOL)
                REMOTE_VPS_TOOL_TOTAL=$((REMOTE_VPS_TOOL_TOTAL + 1))
                case $b in
                    missing)
                        REMOTE_VPS_TOOL_MISSING+=("$a")
                        ;;
                    unstamped)
                        REMOTE_VPS_TOOL_PRESENT=$((REMOTE_VPS_TOOL_PRESENT + 1))
                        REMOTE_VPS_TOOL_UNSTAMPED+=("$a")
                        ;;
                    mismatch)
                        REMOTE_VPS_TOOL_PRESENT=$((REMOTE_VPS_TOOL_PRESENT + 1))
                        REMOTE_VPS_TOOL_STAMP_MISMATCH+=("$a")
                        ;;
                    verified)
                        REMOTE_VPS_TOOL_PRESENT=$((REMOTE_VPS_TOOL_PRESENT + 1))
                        REMOTE_VPS_TOOL_STAMPED=$((REMOTE_VPS_TOOL_STAMPED + 1))
                        ;;
                esac
                ;;
            DATA)
                REMOTE_VPS_DATA_TOTAL=$((REMOTE_VPS_DATA_TOTAL + 1))
                case $b in
                    ready) REMOTE_VPS_DATA_READY=$((REMOTE_VPS_DATA_READY + 1)) ;;
                    missing) REMOTE_VPS_DATA_MISSING+=("$a") ;;
                    stale) REMOTE_VPS_DATA_STALE+=("$a") ;;
                esac
                ;;
            RUNTIME_USER)
                [[ $a == present ]] && REMOTE_VPS_RUNTIME_USER_OK=1 || REMOTE_VPS_RUNTIME_USER_OK=0
                ;;
            RUNTIME_PREFIX)
                [[ $a == present ]] && REMOTE_VPS_RUNTIME_PREFIX_OK=1 || REMOTE_VPS_RUNTIME_PREFIX_OK=0
                ;;
            VERIFY_FILE) REMOTE_VPS_VERIFY_FILE=$a ;;
            VERIFY_SUMMARY) REMOTE_VPS_VERIFY_SUMMARY=$a ;;
        esac
    done <<< "$out"

    if (( REMOTE_VPS_APT_TOTAL == 0 )) && [[ -z $REMOTE_VPS_APT_ERROR ]]; then
        REMOTE_VPS_APT_ERROR="no package list entries were found in the project manifest"
    fi
    if [[ -z $REMOTE_VPS_VERIFY_SUMMARY ]]; then
        if [[ -n $REMOTE_VPS_VERIFY_FILE ]]; then
            REMOTE_VPS_VERIFY_STATUS="unknown"
        else
            REMOTE_VPS_VERIFY_STATUS="none"
        fi
    elif [[ $REMOTE_VPS_VERIFY_SUMMARY =~ ^PASS=([0-9]+)[[:space:]]+FAIL=([0-9]+)[[:space:]]+WARN=([0-9]+) ]]; then
        REMOTE_VPS_VERIFY_PASS=${BASH_REMATCH[1]}
        REMOTE_VPS_VERIFY_FAIL=${BASH_REMATCH[2]}
        REMOTE_VPS_VERIFY_WARN=${BASH_REMATCH[3]}
        if (( REMOTE_VPS_VERIFY_FAIL == 0 )); then
            REMOTE_VPS_VERIFY_STATUS="PASS"
        else
            REMOTE_VPS_VERIFY_STATUS="FAIL"
        fi
    else
        REMOTE_VPS_VERIFY_STATUS="unknown"
    fi
    remote_vps_set_compat
    return 0
}

print_remote_vps_scan() {
    local detail verify_path context

    context="${REMOTE_VPS_COMPAT_TEXT:-remote VPS} · ${REMOTE_VPS_USER}@${REMOTE_VPS_HOST} · read-only scan"
    ui_compact_header "Offensive Box Setup Dashboard" \
        "${REMOTE_VPS_COMPAT_MARK:-$UI_MARK_FAIL}" \
        "${REMOTE_VPS_COMPAT_COLOR:-$C_RED}" "$context"

    if [[ -n ${REMOTE_VPS_SCAN_ERROR:-} ]]; then
        ui_health "$UI_MARK_FAIL" "$C_RED" "Connection" "$REMOTE_VPS_SCAN_ERROR"
        return 0
    fi

    if [[ -n $REMOTE_VPS_APT_ERROR ]]; then
        ui_health "$UI_MARK_WARN" "$C_DIM" "Packages" "could not check (${REMOTE_VPS_APT_ERROR})"
    else
        detail="${REMOTE_VPS_APT_INSTALLED}/${REMOTE_VPS_APT_TOTAL} installed"
        if (( ${#REMOTE_VPS_APT_MISSING[@]} > 0 )); then
            detail+=" · ${#REMOTE_VPS_APT_MISSING[@]} missing"
            ui_health "$UI_MARK_WARN" "$C_YEL" "Packages" "$detail"
        else
            ui_health "$UI_MARK_OK" "$C_GREEN" "Packages" "$detail"
        fi
    fi

    detail="${REMOTE_VPS_TOOL_STAMPED}/${REMOTE_VPS_TOOL_TOTAL} verified · ${REMOTE_VPS_TOOL_PRESENT} present"
    if (( ${#REMOTE_VPS_TOOL_MISSING[@]} > 0 )); then
        detail+=" · ${#REMOTE_VPS_TOOL_MISSING[@]} missing"
    fi
    if (( ${#REMOTE_VPS_TOOL_STAMP_MISMATCH[@]} > 0 )); then
        detail+=" · ${#REMOTE_VPS_TOOL_STAMP_MISMATCH[@]} changed"
    fi
    if (( ${#REMOTE_VPS_TOOL_UNSTAMPED[@]} > 0 )); then
        detail+=" · ${#REMOTE_VPS_TOOL_UNSTAMPED[@]} unverified"
    fi
    if (( REMOTE_VPS_TOOL_STAMPED == REMOTE_VPS_TOOL_TOTAL && REMOTE_VPS_TOOL_TOTAL > 0 )); then
        ui_health "$UI_MARK_OK" "$C_GREEN" "Tools" "$detail"
    else
        ui_health "$UI_MARK_WARN" "$C_YEL" "Tools" "$detail"
    fi

    detail="${REMOTE_VPS_DATA_READY}/${REMOTE_VPS_DATA_TOTAL} ready"
    if (( ${#REMOTE_VPS_DATA_MISSING[@]} > 0 )); then
        detail+=" · ${#REMOTE_VPS_DATA_MISSING[@]} missing"
    fi
    if (( ${#REMOTE_VPS_DATA_STALE[@]} > 0 )); then
        detail+=" · ${#REMOTE_VPS_DATA_STALE[@]} out of date"
    fi
    if (( REMOTE_VPS_DATA_READY == REMOTE_VPS_DATA_TOTAL && REMOTE_VPS_DATA_TOTAL > 0 )); then
        ui_health "$UI_MARK_OK" "$C_GREEN" "Resources" "$detail"
    else
        ui_health "$UI_MARK_WARN" "$C_YEL" "Resources" "$detail"
    fi

    if (( REMOTE_VPS_RUNTIME_USER_OK && REMOTE_VPS_RUNTIME_PREFIX_OK )); then
        ui_health "$UI_MARK_OK" "$C_GREEN" "Runtime" \
            "user ${VPS_HUNTER_USER} present · install folder ${VPS_PREFIX} present"
    else
        ui_health "$UI_MARK_WARN" "$C_YEL" "Runtime" \
            "user ${VPS_HUNTER_USER} or install folder ${VPS_PREFIX} missing (install or repair)"
    fi

    verify_path=$REMOTE_VPS_VERIFY_FILE
    case $REMOTE_VPS_VERIFY_STATUS in
        PASS)
            detail=$(format_remote_vps_verify_summary)
            if (( REMOTE_VPS_VERIFY_WARN > 0 )); then
                ui_health "$UI_MARK_WARN" "$C_YEL" "Checks" "$detail" "$verify_path"
            else
                ui_health "$UI_MARK_OK" "$C_GREEN" "Checks" "$detail" "$verify_path"
            fi
            ;;
        FAIL)
            detail=$(format_remote_vps_verify_summary)
            ui_health "$UI_MARK_FAIL" "$C_RED" "Checks" "$detail" "$verify_path"
            ;;
        unknown)
            ui_health "$UI_MARK_WARN" "$C_YEL" "Checks" "could not read the last report" "$verify_path"
            ;;
        *)
            ui_health "$UI_MARK_INFO" "$C_DIM" "Checks" \
                "not run yet (choose Verify VPS toolset)"
            ;;
    esac
}
