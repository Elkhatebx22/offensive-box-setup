#!/usr/bin/env bash
# =============================================================================
#  lib/dashboard/scan.sh — read-only fast-scan logic for dashboard.sh:
#  host/target detection, parity, manifest package/tool/stamp/data inventory,
#  and latest verification summary. (sourced)
# =============================================================================
# shellcheck shell=bash
# shellcheck disable=SC2034  # DASH_MENU_* globals are consumed by dashboard.sh

_dashboard_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=manifest.sh
# shellcheck disable=SC1091
source "$_dashboard_lib_dir/manifest.sh"
# shellcheck source=../fedora/detect.sh
# shellcheck disable=SC1091
source "$_dashboard_lib_dir/../fedora/detect.sh"

declare -A FED_PINS=() VPS_PINS=()
BURP_VERSION=""
BURP_INSTALLER_SHA256=""
CAIDO_VERSION=""
CAIDO_CLI_SHA256=""
CAIDO_DESKTOP_SHA256=""

PARITY_OK=1
PARITY_RC=0
PARITY_SUMMARY=""
PARITY_OUT=""
declare -a PARITY_FAIL_LINES=()

declare -a FED_CORE_MISSING=() FED_OPT_MISSING=() FED_ADDON_MISSING=()
FED_CORE_TOTAL=0
FED_CORE_INSTALLED=0
FED_OPT_TOTAL=0
FED_OPT_INSTALLED=0
FED_ADDON_TOTAL=0
FED_ADDON_INSTALLED=0
FED_RPM_ERROR=""

declare -a FED_PENTEST_MISSING=() FED_PENTEST_OUTDATED=() FED_PENTEST_UNMANAGED=()
FED_PENTEST_TOTAL=0
FED_PENTEST_PRESENT=0

FED_DATA_TOTAL=0
FED_DATA_READY=0
declare -a FED_DATA_MISSING=()

declare -a VPS_APT_MISSING=()
VPS_APT_TOTAL=0
VPS_APT_INSTALLED=0
VPS_APT_ERROR=""

declare -a VPS_TOOL_MISSING=() VPS_TOOL_STAMP_MISMATCH=() VPS_TOOL_UNSTAMPED=()
VPS_TOOL_TOTAL=0
VPS_TOOL_PRESENT=0
VPS_TOOL_STAMPED=0

VPS_DATA_TOTAL=0
VPS_DATA_READY=0
declare -a VPS_DATA_MISSING=() VPS_DATA_STALE=()

LAST_VERIFY_FILE=""
LAST_VERIFY_SUMMARY=""
LAST_VERIFY_STATUS="none"
LAST_VERIFY_PASS=0
LAST_VERIFY_FAIL=0
LAST_VERIFY_WARN=0

load_pins() {
    local line key val
    FED_PINS=()
    while IFS= read -r line; do
        [[ $line =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]] || continue
        key=${BASH_REMATCH[1]}
        val=${BASH_REMATCH[2]}
        FED_PINS["$key"]=$val
    done < <(manifest_section "$SECURITY_TOOLS" pins)

    VPS_PINS=()
    while IFS= read -r line; do
        [[ $line =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]] || continue
        key=${BASH_REMATCH[1]}
        val=${BASH_REMATCH[2]}
        VPS_PINS["$key"]=$val
    done < <(manifest_block "$VPS_MANIFEST")
}

load_pentest_script_pins() {
    BURP_VERSION=$(script_constant "$PENTEST_SCRIPT" BURP_VERSION)
    BURP_INSTALLER_SHA256=$(script_constant "$PENTEST_SCRIPT" BURP_INSTALLER_SHA256)
    CAIDO_VERSION=$(script_constant "$PENTEST_SCRIPT" CAIDO_VERSION)
    CAIDO_CLI_SHA256=$(script_constant "$PENTEST_SCRIPT" CAIDO_CLI_SHA256)
    CAIDO_DESKTOP_SHA256=$(script_constant "$PENTEST_SCRIPT" CAIDO_DESKTOP_SHA256)
}

scan_parity() {
    local parity_script="$CHECK_PARITY_SCRIPT"
    PARITY_OK=1
    PARITY_RC=0
    PARITY_SUMMARY=""
    PARITY_OUT=""
    PARITY_FAIL_LINES=()
    if [[ ! -x $parity_script ]]; then
        PARITY_OK=0
        PARITY_SUMMARY="the version comparison script (scripts/check-parity.sh) is missing or not executable"
        return 0
    fi
    if PARITY_OUT=$(bash "$parity_script" 2>&1); then
        PARITY_RC=0
    else
        PARITY_RC=$?
    fi
    PARITY_SUMMARY=$(printf '%s\n' "$PARITY_OUT" \
        | sed -n 's/^Summary: //p' | tail -n 1 || true)
    if (( PARITY_RC != 0 )); then
        PARITY_OK=0
        mapfile -t PARITY_FAIL_LINES < <(printf '%s\n' "$PARITY_OUT" \
            | grep -E '^FAIL[[:space:]]' || true)
    fi
}

scan_fedora_desktops() {
    # Read-only desktop / login-manager / launcher scan for the dynamic menu.
    detect_fedora_state "$TARGET_HOME"
}

build_fedora_main_menu() {
    # build_fedora_main_menu — populate DASH_MENU_LABELS / DASH_MENU_ACTIONS
    # using the detected desktop state. Keeps the main menu short: desktops
    # live behind one context-aware "Fedora desktop" entry.
    DASH_MENU_LABELS=()
    DASH_MENU_ACTIONS=()
    local desktop_label="Fedora desktop setup"
    local desktop_desc="No desktop detected · guided setup for GNOME and/or Hyprland/DMS"
    case ${DETECT_DESKTOP_MODE:-none} in
        both)
            desktop_label="Fedora desktops (GNOME + Hyprland/DMS)"
            desktop_desc="Both detected · guided smart setup/update, or choose GNOME or Hyprland/DMS"
            ;;
        gnome)
            desktop_label="Fedora desktop (GNOME)"
            desktop_desc="GNOME detected · guided smart update, add Hyprland/DMS, or choose a desktop"
            ;;
        hyprland)
            desktop_label="Fedora desktop (Hyprland / DMS)"
            desktop_desc="Hyprland/DMS detected · guided smart update, add GNOME, or choose a desktop"
            ;;
    esac
    DASH_MENU_LABELS+=(
        "Checks & verification|Verify the setup, view reports, check versions, refresh status"
        "Logs & cleanup|Read recent logs and delete old logs"
        "System updates|Preview or install Fedora package updates"
        "${desktop_label}|${desktop_desc}"
        "Security / pentest tools|Install tools, wordlists, Burp Suite, and Caido"
        "SSH / remote login security|Check or change remote login with Tailscale or OpenSSH"
        "Connect to a VPS over SSH|Check or update a remote Debian/Ubuntu server"
        "Refresh status|Check this computer again; changes nothing"
        "Exit|Close the dashboard"
    )
    DASH_MENU_ACTIONS=(
        checks logs system_update desktop_setup pentest harden_ssh remote_vps
        refresh exit
    )
}

scan_fedora_rpms() {
    local -a core=() optional=() addon=() all=()
    local -A seen_core=() seen_optional=() seen_addon=() installed=()
    local line section pkg
    FED_CORE_MISSING=()
    FED_OPT_MISSING=()
    FED_ADDON_MISSING=()
    FED_CORE_TOTAL=0
    FED_CORE_INSTALLED=0
    FED_OPT_TOTAL=0
    FED_OPT_INSTALLED=0
    FED_ADDON_TOTAL=0
    FED_ADDON_INSTALLED=0
    FED_RPM_ERROR=""

    for section in media rpm fonts dev kvm system shell clipboard memory; do
        while IFS= read -r line; do
            [[ -n $line && -z ${seen_core[$line]:-} ]] || continue
            seen_core["$line"]=1
            core+=("$line")
        done < <(manifest_section "$USER_APPS" "$section")
    done
    for section in gnome-appearance dev-optional dev-lms flatpak; do
        while IFS= read -r line; do
            [[ -n $line && -z ${seen_core[$line]:-} && -z ${seen_optional[$line]:-} ]] || continue
            seen_optional["$line"]=1
            optional+=("$line")
        done < <(manifest_section "$USER_APPS" "$section")
    done
    for section in web network; do
        while IFS= read -r line; do
            [[ -n $line && -z ${seen_core[$line]:-} && -z ${seen_optional[$line]:-} ]] || continue
            seen_optional["$line"]=1
            optional+=("$line")
        done < <(manifest_section "$SECURITY_TOOLS" "$section")
    done
    for section in hyprland hyprland-login nvidia-620 nvidia-580 nvidia-470xx; do
        while IFS= read -r line; do
            [[ -n $line && -z ${seen_core[$line]:-} && -z ${seen_optional[$line]:-} \
                && -z ${seen_addon[$line]:-} ]] || continue
            seen_addon["$line"]=1
            addon+=("$line")
        done < <(manifest_section "$USER_APPS" "$section")
    done

    all=("${core[@]}" "${optional[@]}" "${addon[@]}")
    FED_CORE_TOTAL=${#core[@]}
    FED_OPT_TOTAL=${#optional[@]}
    FED_ADDON_TOTAL=${#addon[@]}
    if (( ${#all[@]} == 0 )); then
        FED_RPM_ERROR="no package list entries were found in the project files"
        return 0
    fi
    if ! command -v rpm >/dev/null 2>&1; then
        FED_RPM_ERROR="the rpm command is not available on this computer"
        return 0
    fi

    while IFS= read -r pkg; do
        [[ -n $pkg ]] && installed["$pkg"]=1
    done < <(rpm -q --qf '%{NAME}\n' -- "${all[@]}" 2>/dev/null || true)

    for pkg in "${core[@]}"; do
        if [[ -n ${installed[$pkg]:-} ]]; then
            FED_CORE_INSTALLED=$((FED_CORE_INSTALLED + 1))
        else
            FED_CORE_MISSING+=("$pkg")
        fi
    done
    for pkg in "${optional[@]}"; do
        if [[ -n ${installed[$pkg]:-} ]]; then
            FED_OPT_INSTALLED=$((FED_OPT_INSTALLED + 1))
        else
            FED_OPT_MISSING+=("$pkg")
        fi
    done
    for pkg in "${addon[@]}"; do
        if [[ -n ${installed[$pkg]:-} ]]; then
            FED_ADDON_INSTALLED=$((FED_ADDON_INSTALLED + 1))
        else
            FED_ADDON_MISSING+=("$pkg")
        fi
    done
}

scan_fedora_pentest() {
    local home=$1
    local method name rest key bin stamp stored
    FED_PENTEST_MISSING=()
    FED_PENTEST_OUTDATED=()
    FED_PENTEST_UNMANAGED=()
    FED_PENTEST_TOTAL=0
    FED_PENTEST_PRESENT=0
    [[ -n $home && -d $home ]] || return 0

    while read -r method name rest; do
        [[ -z ${method:-} || $method == \#* || -z ${name:-} ]] && continue
        rest=${rest:-}
        FED_PENTEST_TOTAL=$((FED_PENTEST_TOTAL + 1))
        key="$method|$name|$rest"
        bin="$home/.local/bin/$name"
        stamp="$home/.local/share/pentest/stamps/$name"
        if [[ ! -x $bin ]]; then
            FED_PENTEST_MISSING+=("$name")
        elif fedora_stamp_matches "$stamp" "$key" "$bin"; then
            FED_PENTEST_PRESENT=$((FED_PENTEST_PRESENT + 1))
        elif [[ -f $stamp && ! -L $stamp ]]; then
            stored=$(sed -n '1p' -- "$stamp" 2>/dev/null || true)
            if [[ $stored == "$key" ]]; then
                FED_PENTEST_OUTDATED+=("$name (installed file changed)")
            else
                FED_PENTEST_OUTDATED+=("$name (installed version does not match)")
            fi
        else
            FED_PENTEST_UNMANAGED+=("$name (no version record)")
        fi
    done < <(manifest_section "$SECURITY_TOOLS" external)
}

scan_fedora_data() {
    local home=$1
    local url sha file key dir link stamp bin cli desktop wrapper
    local asset_ok asset_count found
    FED_DATA_TOTAL=0
    FED_DATA_READY=0
    FED_DATA_MISSING=()
    [[ -n $home && -d $home ]] || return 0

    # Burp Suite: pinned launcher stamp (key + launcher sha256) and bundled JRE.
    FED_DATA_TOTAL=$((FED_DATA_TOTAL + 1))
    dir="$home/.local/opt/burpsuite"
    bin="$home/.local/bin/burpsuite"
    stamp="$home/.local/share/pentest/stamps/burpsuite"
    key=""
    if [[ -n $BURP_VERSION && -n $BURP_INSTALLER_SHA256 ]]; then
        key="burp|$BURP_VERSION|$BURP_INSTALLER_SHA256"
    fi
    if [[ -d $dir && ! -L $dir && -x $dir/BurpSuite && -x $dir/jre/bin/java ]] \
        && fedora_stamp_matches "$stamp" "$key" "$bin"; then
        FED_DATA_READY=$((FED_DATA_READY + 1))
    else
        FED_DATA_MISSING+=("Burp Suite")
    fi

    # Caido Desktop + CLI: key-only stamp (both archive pins) and installed files.
    FED_DATA_TOTAL=$((FED_DATA_TOTAL + 1))
    dir="$home/.local/opt/caido-desktop"
    bin="$home/.local/bin/caido"
    cli="$home/.local/bin/caido-cli"
    desktop="$home/.local/share/applications/caido.desktop"
    stamp="$home/.local/share/pentest/stamps/caido"
    key=""
    if [[ -n $CAIDO_VERSION && -n $CAIDO_CLI_SHA256 && -n $CAIDO_DESKTOP_SHA256 ]]; then
        key="caido|$CAIDO_VERSION|$CAIDO_CLI_SHA256|$CAIDO_DESKTOP_SHA256"
    fi
    if [[ -d $dir && ! -L $dir && -x $dir/caido && -x $bin && ! -L $bin \
        && -x $cli && ! -L $cli && -f $desktop && ! -L $desktop ]] \
        && fedora_stamp_matches "$stamp" "$key"; then
        FED_DATA_READY=$((FED_DATA_READY + 1))
    else
        FED_DATA_MISSING+=("Caido")
    fi

    # SecLists sparse clone must sit at the pinned tag commit.
    FED_DATA_TOTAL=$((FED_DATA_TOTAL + 1))
    dir="$home/tools/wordlists/SecLists"
    if [[ -d $dir/Discovery/Web-Content && ! -L $dir ]] \
        && [[ -n ${FED_PINS[SECLISTS_REF]:-} ]] \
        && command -v git >/dev/null 2>&1 \
        && [[ "$(git -c safe.directory="$dir" -c core.fsmonitor=false \
                -C "$dir" rev-parse HEAD 2>/dev/null || true)" == "${FED_PINS[SECLISTS_REF]}" ]]; then
        FED_DATA_READY=$((FED_DATA_READY + 1))
    else
        FED_DATA_MISSING+=("SecLists")
    fi

    # Assetnote wordlists must exist and match their pinned sha256 values.
    FED_DATA_TOTAL=$((FED_DATA_TOTAL + 1))
    dir="$home/tools/wordlists/Assetnote"
    asset_ok=1
    asset_count=0
    [[ -d $dir && ! -L $dir ]] || asset_ok=0
    while IFS=$'\t' read -r url sha; do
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
    done < <(printf '%s\t%s\n' \
        "${FED_PINS[ASSETNOTE_APIROUTES_URL]:-}" "${FED_PINS[ASSETNOTE_APIROUTES_SHA256]:-}" \
        "${FED_PINS[ASSETNOTE_PARAMS_URL]:-}" "${FED_PINS[ASSETNOTE_PARAMS_SHA256]:-}" \
        "${FED_PINS[ASSETNOTE_PHP_URL]:-}" "${FED_PINS[ASSETNOTE_PHP_SHA256]:-}")
    if (( asset_count == 3 && asset_ok == 1 )); then
        FED_DATA_READY=$((FED_DATA_READY + 1))
    else
        FED_DATA_MISSING+=("Assetnote wordlists")
    fi

    # gf patterns: pinned stamp, pattern dir, and ~/.gf link target.
    FED_DATA_TOTAL=$((FED_DATA_TOTAL + 1))
    dir="$home/.local/share/pentest/gf"
    link="$home/.gf"
    stamp="$home/.local/share/pentest/stamps/gf-patterns"
    key=""
    if [[ -n ${FED_PINS[GF_REF]:-} && -n ${FED_PINS[GF_TARBALL_SHA256]:-} ]]; then
        key="gf|${FED_PINS[GF_REF]}|${FED_PINS[GF_TARBALL_SHA256]}"
    fi
    if [[ -n $key && -d $dir && ! -L $dir && -L $link \
        && "$(readlink "$link" 2>/dev/null || true)" == "$dir" \
        && -n "$(find "$dir" -maxdepth 1 -type f -name '*.json' -print -quit 2>/dev/null || true)" ]] \
        && fedora_stamp_matches "$stamp" "$key"; then
        FED_DATA_READY=$((FED_DATA_READY + 1))
    else
        FED_DATA_MISSING+=("gf patterns")
    fi

    # nuclei templates: pinned stamp + extracted YAML tree.
    FED_DATA_TOTAL=$((FED_DATA_TOTAL + 1))
    dir="$home/.local/share/pentest/nuclei-templates"
    stamp="$home/.local/share/pentest/stamps/nuclei-templates"
    key=""
    if [[ -n ${FED_PINS[NUCLEI_TEMPLATES_TAG]:-} && -n ${FED_PINS[NUCLEI_TEMPLATES_SHA256]:-} ]]; then
        key="nuclei-templates|${FED_PINS[NUCLEI_TEMPLATES_TAG]}|${FED_PINS[NUCLEI_TEMPLATES_SHA256]}"
    fi
    found=""
    if [[ -n $key && -d $dir && ! -L $dir ]]; then
        found=$(find "$dir" -type f \( -name '*.yaml' -o -name '*.yml' \) -print -quit 2>/dev/null || true)
    fi
    if [[ -n $found ]] && fedora_stamp_matches "$stamp" "$key"; then
        FED_DATA_READY=$((FED_DATA_READY + 1))
    else
        FED_DATA_MISSING+=("nuclei templates")
    fi

    # nuclei wrapper must disable auto-update and point at pinned templates.
    FED_DATA_TOTAL=$((FED_DATA_TOTAL + 1))
    wrapper="$home/.local/bin/nuclei"
    dir="$home/.local/share/pentest/nuclei-templates"
    if [[ -f $wrapper && ! -L $wrapper && -x $wrapper ]] \
        && grep -Fq "NUCLEI_TEMPLATES_DIR=$dir" "$wrapper" 2>/dev/null \
        && grep -Fq -- '-duc "$@"' "$wrapper" 2>/dev/null; then
        FED_DATA_READY=$((FED_DATA_READY + 1))
    else
        FED_DATA_MISSING+=("nuclei wrapper")
    fi
}

scan_vps_apt() {
    local -a packages=()
    local -A installed=()
    local line pkg status
    VPS_APT_MISSING=()
    VPS_APT_TOTAL=0
    VPS_APT_INSTALLED=0
    VPS_APT_ERROR=""

    while IFS= read -r line; do
        [[ -n $line ]] && packages+=("$line")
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
    VPS_APT_TOTAL=${#packages[@]}
    if (( VPS_APT_TOTAL == 0 )); then
        VPS_APT_ERROR="no package list entries were found in the project files"
        return 0
    fi
    if ! command -v dpkg-query >/dev/null 2>&1; then
        VPS_APT_ERROR="the dpkg-query command is not available on this computer"
        return 0
    fi

    while IFS=$'\t' read -r pkg status; do
        [[ -n ${pkg:-} && $status == "install ok installed" ]] && installed["$pkg"]=1
    done < <(dpkg-query -W -f='${Package}\t${Status}\n' 2>/dev/null || true)

    for pkg in "${packages[@]}"; do
        if [[ -n ${installed[$pkg]:-} ]]; then
            VPS_APT_INSTALLED=$((VPS_APT_INSTALLED + 1))
        else
            VPS_APT_MISSING+=("$pkg")
        fi
    done
}

vps_expected_stamp_key() {
    local name=$1 type=$2 version=$3 src=$4 entry=$5 deps=$6 workdir=$7
    local lock_hash=""
    case $type in
        go)
            printf 'go|%s@%s' "$src" "$version"
            if [[ $name == nuclei ]]; then
                printf '|wrapper:1'
            fi
            ;;
        pipx)
            [[ -f "$VPS_LOCK_DIR/python/$name.txt" && ! -L "$VPS_LOCK_DIR/python/$name.txt" ]] || return 1
            lock_hash=$(sha256sum "$VPS_LOCK_DIR/python/$name.txt" | awk '{print $1}')
            [[ -n $lock_hash ]] || return 1
            printf 'pipx|%s==%s|lock:%s' "$src" "$version" "$lock_hash"
            ;;
        gem)
            [[ -f "$VPS_LOCK_DIR/ruby/$name.txt" && ! -L "$VPS_LOCK_DIR/ruby/$name.txt" ]] || return 1
            lock_hash=$(sha256sum "$VPS_LOCK_DIR/ruby/$name.txt" | awk '{print $1}')
            [[ -n $lock_hash ]] || return 1
            printf 'gem|%s@%s|lock:%s' "$src" "$version" "$lock_hash"
            ;;
        gitpy)
            [[ -f "$VPS_LOCK_DIR/python/$name.txt" && ! -L "$VPS_LOCK_DIR/python/$name.txt" ]] || return 1
            lock_hash=$(sha256sum "$VPS_LOCK_DIR/python/$name.txt" | awk '{print $1}')
            [[ -n $lock_hash ]] || return 1
            printf 'gitpy|%s@%s|entry:%s|deps:%s|workdir:%s|lock:%s' \
                "$src" "$version" "$entry" "$deps" "$workdir" "$lock_hash"
            ;;
        *)
            return 1
            ;;
    esac
}

scan_vps_tools() {
    local name type version src entry deps workdir
    local bin stamp expected_key
    VPS_TOOL_MISSING=()
    VPS_TOOL_STAMP_MISMATCH=()
    VPS_TOOL_UNSTAMPED=()
    VPS_TOOL_TOTAL=0
    VPS_TOOL_PRESENT=0
    VPS_TOOL_STAMPED=0

    while IFS=$'\t' read -r name type version src entry deps _ workdir _; do
        [[ -z ${name:-} || $name == \#* || -z ${type:-} ]] && continue
        VPS_TOOL_TOTAL=$((VPS_TOOL_TOTAL + 1))
        bin="/usr/local/bin/$name"
        stamp="$VPS_STAMP_DIR/$name"
        if [[ ! -x $bin ]]; then
            VPS_TOOL_MISSING+=("$name")
            continue
        fi
        VPS_TOOL_PRESENT=$((VPS_TOOL_PRESENT + 1))
        if [[ ! -f $stamp || -L $stamp ]]; then
            VPS_TOOL_UNSTAMPED+=("$name")
            continue
        fi
        expected_key=""
        if expected_key=$(vps_expected_stamp_key \
            "$name" "$type" "$version" "$src" "$entry" "$deps" "$workdir"); then
            if vps_stamp_matches "$stamp" "$expected_key" "$bin"; then
                VPS_TOOL_STAMPED=$((VPS_TOOL_STAMPED + 1))
            else
                VPS_TOOL_STAMP_MISMATCH+=("$name ($version; stamp/artifact mismatch)")
            fi
        else
            VPS_TOOL_STAMP_MISMATCH+=("$name (lock file missing; expected $version)")
        fi
    done < <(manifest_block "$VPS_MANIFEST")
}

record_vps_data() {
    local label=$1 stamp_name=$2 key=$3 present=$4 artifact=${5:-}
    local stamp
    VPS_DATA_TOTAL=$((VPS_DATA_TOTAL + 1))
    if (( ! present )); then
        VPS_DATA_MISSING+=("$label")
        return 0
    fi
    stamp="$VPS_STAMP_DIR/$stamp_name"
    if vps_stamp_matches "$stamp" "$key" "$artifact"; then
        VPS_DATA_READY=$((VPS_DATA_READY + 1))
    else
        VPS_DATA_STALE+=("$label (stamp/artifact mismatch)")
    fi
}

scan_vps_data() {
    local present found url sha file key
    local sec_tag sec_ref asset_tag gf_ref massdns_ref resolvers_sha nuclei_tag nuclei_sha
    local dir link asset_ok asset_count
    VPS_DATA_TOTAL=0
    VPS_DATA_READY=0
    VPS_DATA_MISSING=()
    VPS_DATA_STALE=()

    sec_tag=${VPS_PINS[SECLISTS_TAG]:-}
    sec_ref=${VPS_PINS[SECLISTS_REF]:-}
    asset_tag=${VPS_PINS[ASSETNOTE_TAG]:-}
    gf_ref=${VPS_PINS[GF_REF]:-}
    massdns_ref=${VPS_PINS[MASSDNS_REF]:-}
    resolvers_sha=${VPS_PINS[RESOLVERS_SHA256]:-}
    nuclei_tag=${VPS_PINS[NUCLEI_TEMPLATES_TAG]:-}
    nuclei_sha=${VPS_PINS[NUCLEI_TEMPLATES_SHA256]:-}

    key=""
    if [[ -n $sec_tag && -n $sec_ref ]]; then
        key="seclists|${sec_tag}|${sec_ref}"
    fi
    dir="$VPS_PREFIX/wordlists/SecLists"
    present=0
    if [[ -n $key && -d $dir/Discovery/Web-Content && -d $dir/Discovery/DNS \
        && -d $dir/Fuzzing && -d $dir/Passwords/Common-Credentials \
        && ! -L $dir ]] && command -v git >/dev/null 2>&1 \
        && [[ "$(git -c safe.directory="$dir" -c core.fsmonitor=false \
                -C "$dir" rev-parse HEAD 2>/dev/null || true)" == "$sec_ref" ]]; then
        present=1
    fi
    record_vps_data "SecLists" "SecLists" "$key" "$present"

    dir="$VPS_PREFIX/wordlists/Assetnote"
    asset_ok=1
    asset_count=0
    [[ -d $dir && ! -L $dir ]] || asset_ok=0
    while IFS=$'\t' read -r url sha; do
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
    done < <(printf '%s\t%s\n' \
        "${VPS_PINS[ASSETNOTE_APIROUTES_URL]:-}" "${VPS_PINS[ASSETNOTE_APIROUTES_SHA256]:-}" \
        "${VPS_PINS[ASSETNOTE_PARAMS_URL]:-}" "${VPS_PINS[ASSETNOTE_PARAMS_SHA256]:-}" \
        "${VPS_PINS[ASSETNOTE_PHP_URL]:-}" "${VPS_PINS[ASSETNOTE_PHP_SHA256]:-}")
    present=0
    key=""
    if [[ -n $asset_tag ]] && (( asset_count == 3 && asset_ok == 1 )); then
        present=1
        key="assetnote|${asset_tag}|${VPS_PINS[ASSETNOTE_APIROUTES_URL]}|${VPS_PINS[ASSETNOTE_APIROUTES_SHA256]}|${VPS_PINS[ASSETNOTE_PARAMS_URL]}|${VPS_PINS[ASSETNOTE_PARAMS_SHA256]}|${VPS_PINS[ASSETNOTE_PHP_URL]}|${VPS_PINS[ASSETNOTE_PHP_SHA256]}"
    fi
    record_vps_data "Assetnote wordlists" "assetnote-wordlists" "$key" "$present"

    key=""
    if [[ -n $gf_ref ]]; then
        key="gf|${gf_ref}"
    fi
    dir="$VPS_PREFIX/config/gf"
    link="$VPS_HUNTER_HOME/.gf"
    present=0
    if [[ -n $key && -d $dir && ! -L $dir && -L $link \
        && "$(readlink "$link" 2>/dev/null || true)" == "$dir" \
        && -n "$(find "$dir" -maxdepth 1 -type f -name '*.json' -print -quit 2>/dev/null || true)" ]]; then
        present=1
    fi
    record_vps_data "gf patterns" "gf-patterns" "$key" "$present"

    dir="$VPS_PREFIX/config/resolvers.txt"
    key=""
    if [[ -n $massdns_ref && -n $resolvers_sha ]]; then
        key="resolvers|${massdns_ref}|${resolvers_sha}"
    fi
    present=0
    if [[ -n $key && -f $dir && ! -L $dir && -s $dir ]] \
        && [[ "$(sha256sum -- "$dir" 2>/dev/null | awk '{print $1}')" == "$resolvers_sha" ]]; then
        present=1
    fi
    record_vps_data "resolvers.txt" "resolvers" "$key" "$present" "$dir"

    key=""
    if [[ -n $nuclei_tag && -n $nuclei_sha ]]; then
        key="nuclei-templates|${nuclei_tag}|${nuclei_sha}"
    fi
    dir="$VPS_PREFIX/nuclei-templates"
    link="$VPS_HUNTER_HOME/nuclei-templates"
    found=""
    if [[ -n $key && -d $dir && ! -L $dir ]]; then
        found=$(find "$dir" -type f \( -name '*.yaml' -o -name '*.yml' \) -print -quit 2>/dev/null || true)
    fi
    present=0
    if [[ -n $found && -L $link \
        && "$(readlink "$link" 2>/dev/null || true)" == "$dir" ]]; then
        present=1
    fi
    record_vps_data "nuclei templates" "nuclei-templates" "$key" "$present"
}

latest_log_file() {
    local -a dirs=()
    local d
    for d in "$@"; do
        if [[ -d $d ]]; then
            dirs+=("$d")
        fi
    done
    (( ${#dirs[@]} > 0 )) || return 0
    find "${dirs[@]}" -maxdepth 1 -type f -name '*.log' \
        -printf '%T@\t%p\n' 2>/dev/null \
        | sort -t $'\t' -k1,1nr | head -n 1 | cut -f2- || true
}

scan_latest_verify() {
    local file="" line="" stripped=""
    LAST_VERIFY_FILE=""
    LAST_VERIFY_SUMMARY=""
    LAST_VERIFY_STATUS="none"
    LAST_VERIFY_PASS=0
    LAST_VERIFY_FAIL=0
    LAST_VERIFY_WARN=0

    if [[ $TARGET == fedora ]]; then
        file=$(latest_log_file "$FEDORA_LOG_DIR/99-verify")
    elif [[ $TARGET == vps ]]; then
        file=$(latest_log_file "$VPS_LOG_DIR/verify" "$VPS_HUNTER_LOG_DIR/verify")
    fi
    [[ -n $file && -r $file ]] || return 0
    LAST_VERIFY_FILE=$file

    if [[ $TARGET == fedora ]]; then
        line=$(grep -E 'RESULT:[[:space:]]*PASS=[0-9]+' "$file" | tail -n 1 || true)
        if [[ $line == *RESULT:* ]]; then
            line=${line#*RESULT: }
            stripped=$(printf '%s\n' "$line" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
            if [[ $stripped =~ ^PASS=[0-9]+[[:space:]]+FAIL=[0-9]+[[:space:]]+WARN=[0-9]+ ]]; then
                LAST_VERIFY_SUMMARY=$stripped
            fi
        fi
    else
        line=$(grep -E 'Summary:[[:space:]]*PASS=[0-9]+' "$file" | tail -n 1 || true)
        if [[ $line == *Summary:* ]]; then
            line=${line#*Summary: }
            stripped=$(printf '%s\n' "$line" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
            if [[ $stripped =~ ^PASS=[0-9]+[[:space:]]+FAIL=[0-9]+[[:space:]]+WARN=[0-9]+ ]]; then
                LAST_VERIFY_SUMMARY=$stripped
            fi
        fi
    fi

    if [[ -z $LAST_VERIFY_SUMMARY ]]; then
        LAST_VERIFY_STATUS="unknown"
    elif [[ $LAST_VERIFY_SUMMARY =~ ^PASS=([0-9]+)[[:space:]]+FAIL=([0-9]+)[[:space:]]+WARN=([0-9]+) ]]; then
        LAST_VERIFY_PASS=${BASH_REMATCH[1]}
        LAST_VERIFY_FAIL=${BASH_REMATCH[2]}
        LAST_VERIFY_WARN=${BASH_REMATCH[3]}
        if (( LAST_VERIFY_FAIL == 0 )); then
            LAST_VERIFY_STATUS="PASS"
        else
            LAST_VERIFY_STATUS="FAIL"
        fi
    else
        LAST_VERIFY_STATUS="unknown"
    fi
}

format_host_os() {
    local text=${OS_PRETTY:-${OS_ID:-unknown}}
    if [[ -n ${OS_VERSION_ID:-} && $text != *"$OS_VERSION_ID"* ]]; then
        text+=" ${OS_VERSION_ID}"
    fi
    printf '%s' "$text"
}

format_verify_summary() {
    local text="${LAST_VERIFY_PASS} passed · ${LAST_VERIFY_FAIL} failed"
    if (( LAST_VERIFY_WARN == 1 )); then
        text+=" · 1 warning"
    elif (( LAST_VERIFY_WARN > 1 )); then
        text+=" · ${LAST_VERIFY_WARN} warnings"
    fi
    printf '%s' "$text"
}

format_parity_summary() {
    local text="" rpm_warn
    if [[ $PARITY_SUMMARY =~ matched=([0-9]+)[[:space:]]+mismatches=([0-9]+) ]]; then
        text="${BASH_REMATCH[1]} shared tools match · ${BASH_REMATCH[2]} differ"
        if [[ $PARITY_SUMMARY =~ pins_checked=([0-9]+)[[:space:]]+pin_mismatches=([0-9]+) ]]; then
            text+=" · ${BASH_REMATCH[1]} shared data versions checked"
            if (( BASH_REMATCH[2] > 0 )); then
                text+=", ${BASH_REMATCH[2]} differ"
            fi
        fi
        if [[ $PARITY_SUMMARY =~ unpinned_shared_rpm=([0-9]+) ]]; then
            rpm_warn=${BASH_REMATCH[1]}
            if (( rpm_warn == 1 )); then
                text+=" · 1 Fedora package has no pinned version"
            elif (( rpm_warn > 1 )); then
                text+=" · ${rpm_warn} Fedora packages have no pinned version"
            fi
        fi
    elif [[ -n $PARITY_SUMMARY ]]; then
        text=$PARITY_SUMMARY
    fi
    printf '%s' "$text"
}

refresh_scan_data() {
    scan_parity
    if [[ $TARGET == fedora ]]; then
        scan_fedora_desktops
        scan_fedora_rpms
        scan_fedora_pentest "$TARGET_HOME"
        scan_fedora_data "$TARGET_HOME"
    elif [[ $TARGET == vps ]]; then
        scan_vps_apt
        scan_vps_tools
        scan_vps_data
    fi
    scan_latest_verify
}

print_fast_scan() {
    local compat_text compat_mark compat_color detail
    local user_text missing present verify_path parity_detail
    local parity_mark parity_color rpm_warn

    if [[ -n $TARGET_USER_NAME ]]; then
        user_text="$TARGET_USER_NAME"
    else
        user_text="no desktop user found"
    fi

    if [[ $TARGET == fedora ]]; then
        if [[ $OS_VERSION_ID == 45 ]]; then
            compat_mark=$UI_MARK_OK compat_color=$C_GREEN compat_text="Fedora 45"
        else
            compat_mark=$UI_MARK_WARN compat_color=$C_YEL
            compat_text="Fedora ${OS_VERSION_ID:-?} · set up for 45"
        fi
    elif [[ $TARGET == vps ]]; then
        compat_mark=$UI_MARK_OK compat_color=$C_GREEN compat_text="Debian/Ubuntu"
    else
        compat_mark=$UI_MARK_FAIL compat_color=$C_RED
        compat_text="not supported · actions unavailable"
    fi
    ui_compact_header "Offensive Box Setup Dashboard" "$compat_mark" "$compat_color" \
        "${compat_text} · ${user_text} · ${ARCH} · read-only scan"

    if (( PARITY_OK )); then
        detail="match"
        parity_detail=$(format_parity_summary)
        [[ -n $parity_detail ]] && detail+=" · $parity_detail"
        parity_mark=$UI_MARK_OK
        parity_color=$C_GREEN
        if [[ $PARITY_SUMMARY =~ unpinned_shared_rpm=([0-9]+) ]]; then
            rpm_warn=${BASH_REMATCH[1]}
            if (( rpm_warn > 0 )); then
                parity_mark=$UI_MARK_WARN
                parity_color=$C_YEL
            fi
        fi
        ui_health "$parity_mark" "$parity_color" "Versions" "$detail"
    else
        detail="differences found (exit ${PARITY_RC})"
        parity_detail=$(format_parity_summary)
        [[ -n $parity_detail ]] && detail+=" · $parity_detail"
        ui_health "$UI_MARK_FAIL" "$C_RED" "Versions" "$detail"
    fi

    if [[ $TARGET == fedora ]]; then
        if [[ -n $FED_RPM_ERROR ]]; then
            ui_health "$UI_MARK_WARN" "$C_DIM" "Packages" "could not check ($FED_RPM_ERROR)"
        else
            detail="required ${FED_CORE_INSTALLED}/${FED_CORE_TOTAL} · optional ${FED_OPT_INSTALLED}/${FED_OPT_TOTAL} · add-ons ${FED_ADDON_INSTALLED}/${FED_ADDON_TOTAL}"
            if (( ${#FED_CORE_MISSING[@]} > 0 )); then
                ui_health "$UI_MARK_FAIL" "$C_RED" "Packages" "$detail"
            elif (( ${#FED_OPT_MISSING[@]} > 0 || ${#FED_ADDON_MISSING[@]} > 0 )); then
                ui_health "$UI_MARK_WARN" "$C_YEL" "Packages" "$detail"
            else
                ui_health "$UI_MARK_OK" "$C_GREEN" "Packages" "$detail"
            fi
        fi

        detail="$(detect_desktop_summary) · launchers: ${DETECT_DESKTOP_ENTRY_COUNT} apps"
        if [[ ${DETECT_DESKTOP_MODE:-none} == none ]]; then
            ui_health "$UI_MARK_WARN" "$C_YEL" "Desktop" "$detail"
        else
            ui_health "$UI_MARK_OK" "$C_GREEN" "Desktop" "$detail"
        fi

        if [[ -z $TARGET_HOME || ! -d $TARGET_HOME ]]; then
            ui_health "$UI_MARK_WARN" "$C_DIM" "Security" "could not check (desktop user home not found)"
        else
            missing=${#FED_PENTEST_MISSING[@]}
            present=$((FED_PENTEST_TOTAL - missing))
            detail="${FED_PENTEST_PRESENT}/${FED_PENTEST_TOTAL} verified"
            if (( present > FED_PENTEST_PRESENT )); then
                detail+=" · $((present - FED_PENTEST_PRESENT)) unverified"
            fi
            if (( ${#FED_PENTEST_OUTDATED[@]} > 0 )); then
                detail+=" · ${#FED_PENTEST_OUTDATED[@]} outdated"
            fi
            if (( missing > 0 )); then
                detail+=" · ${missing} missing"
            fi
            detail+=" · wordlists/data ${FED_DATA_READY}/${FED_DATA_TOTAL}"
            if (( FED_PENTEST_PRESENT == FED_PENTEST_TOTAL \
                && FED_DATA_READY == FED_DATA_TOTAL )); then
                ui_health "$UI_MARK_OK" "$C_GREEN" "Security" "$detail"
            else
                ui_health "$UI_MARK_WARN" "$C_YEL" "Security" "$detail"
            fi
        fi
    elif [[ $TARGET == vps ]]; then
        if [[ -n $VPS_APT_ERROR ]]; then
            ui_health "$UI_MARK_WARN" "$C_DIM" "Packages" "could not check ($VPS_APT_ERROR)"
        else
            detail="${VPS_APT_INSTALLED}/${VPS_APT_TOTAL} installed"
            if (( ${#VPS_APT_MISSING[@]} > 0 )); then
                detail+=" · ${#VPS_APT_MISSING[@]} missing"
                ui_health "$UI_MARK_WARN" "$C_YEL" "Packages" "$detail"
            else
                ui_health "$UI_MARK_OK" "$C_GREEN" "Packages" "$detail"
            fi
        fi
        detail="${VPS_TOOL_STAMPED}/${VPS_TOOL_TOTAL} verified · ${VPS_TOOL_PRESENT} present"
        if (( ${#VPS_TOOL_MISSING[@]} > 0 )); then
            detail+=" · ${#VPS_TOOL_MISSING[@]} missing"
        fi
        if (( ${#VPS_TOOL_STAMP_MISMATCH[@]} > 0 )); then
            detail+=" · ${#VPS_TOOL_STAMP_MISMATCH[@]} changed"
        fi
        if (( ${#VPS_TOOL_UNSTAMPED[@]} > 0 )); then
            detail+=" · ${#VPS_TOOL_UNSTAMPED[@]} unverified"
        fi
        if (( VPS_TOOL_STAMPED == VPS_TOOL_TOTAL && VPS_TOOL_TOTAL > 0 )); then
            ui_health "$UI_MARK_OK" "$C_GREEN" "Tools" "$detail"
        else
            ui_health "$UI_MARK_WARN" "$C_YEL" "Tools" "$detail"
        fi
        detail="${VPS_DATA_READY}/${VPS_DATA_TOTAL} ready"
        if (( ${#VPS_DATA_MISSING[@]} > 0 )); then
            detail+=" · ${#VPS_DATA_MISSING[@]} missing"
        fi
        if (( ${#VPS_DATA_STALE[@]} > 0 )); then
            detail+=" · ${#VPS_DATA_STALE[@]} out of date"
        fi
        if (( VPS_DATA_READY == VPS_DATA_TOTAL && VPS_DATA_TOTAL > 0 )); then
            ui_health "$UI_MARK_OK" "$C_GREEN" "Resources" "$detail"
        else
            ui_health "$UI_MARK_WARN" "$C_YEL" "Resources" "$detail"
        fi
        if id -u "$VPS_HUNTER_USER" >/dev/null 2>&1 && [[ -d $VPS_PREFIX ]]; then
            ui_health "$UI_MARK_OK" "$C_GREEN" "Runtime" \
                "user ${VPS_HUNTER_USER} present · install folder ${VPS_PREFIX} present"
        else
            ui_health "$UI_MARK_WARN" "$C_YEL" "Runtime" \
                "user ${VPS_HUNTER_USER} or install folder ${VPS_PREFIX} missing (install or repair)"
        fi
    fi

    verify_path=""
    [[ -n $LAST_VERIFY_FILE ]] && verify_path=$(short_display_path "$LAST_VERIFY_FILE")
    case $LAST_VERIFY_STATUS in
        PASS)
            detail=$(format_verify_summary)
            if (( LAST_VERIFY_WARN > 0 )); then
                ui_health "$UI_MARK_WARN" "$C_YEL" "Checks" "$detail" "$verify_path"
            else
                ui_health "$UI_MARK_OK" "$C_GREEN" "Checks" "$detail" "$verify_path"
            fi
            ;;
        FAIL)
            detail=$(format_verify_summary)
            ui_health "$UI_MARK_FAIL" "$C_RED" "Checks" "$detail" "$verify_path"
            ;;
        unknown)
            ui_health "$UI_MARK_WARN" "$C_YEL" "Checks" "could not read the last report" "$verify_path"
            ;;
        *)
            ui_health "$UI_MARK_INFO" "$C_DIM" "Checks" \
                "not run yet (open Checks & verification)"
            ;;
    esac
}

print_fast_scan_details() {
    local compat_text compat_color user_text detail summary_text
    ui_kv "Computer:" "$(format_host_os)"
    ui_kv "Setup:" "$TARGET_LABEL"
    if [[ -n $TARGET_USER_NAME ]]; then
        user_text="$TARGET_USER_NAME"
        [[ -n $TARGET_HOME ]] && user_text="$user_text (home: $TARGET_HOME)"
    else
        user_text="could not find a desktop user account"
    fi
    ui_kv "User:" "$user_text"
    ui_kv "Project:" "$ROOT_DIR"
    if [[ $ARCH == x86_64 ]]; then
        ui_kv "System:" "$ARCH"
    else
        ui_kv "System:" "$ARCH (downloads in this project need x86_64)"
    fi

    if [[ $TARGET == fedora ]]; then
        if [[ $OS_VERSION_ID == 45 ]]; then
            compat_text="supported (Fedora 45)"
            compat_color=$C_GREEN
        else
            compat_text="warning: this setup needs Fedora 45, but this computer reports ${OS_VERSION_ID:-unknown}"
            compat_color=$C_YEL
        fi
    elif [[ $TARGET == vps ]]; then
        compat_text="supported (Debian/Ubuntu family)"
        compat_color=$C_GREEN
    else
        compat_text="not supported; system actions are unavailable"
        compat_color=$C_RED
    fi
    ui_kv "Support:" "$compat_text" "$compat_color"

    ui_section "Version match between desktop and server"
    if (( PARITY_OK )); then
        printf '  %sMatch%s' "$C_GREEN" "$C_RESET"
        summary_text=$(format_parity_summary)
        [[ -n $summary_text ]] && printf ' · %s' "$summary_text"
        printf '\n'
    else
        printf '  %sDifferences found%s (exit %d)\n' "$C_RED" "$C_RESET" "$PARITY_RC"
        summary_text=$(format_parity_summary)
        [[ -n $summary_text ]] && ui_kv "Details:" "$summary_text"
        print_capped_items "Differences:" 12 "${PARITY_FAIL_LINES[@]}"
    fi

    if [[ $TARGET == fedora ]]; then
        ui_section "Detected desktop"
        ui_kv "Desktops:" "$(detect_desktop_summary)"
        ui_kv "Launchers:" "$(detect_launchers_summary) ($DETECT_DESKTOP_ENTRY_COUNT .desktop entries)"
        ui_section "Fedora packages, security tools & data"
        if [[ -n $FED_RPM_ERROR ]]; then
            ui_kv "Packages:" "could not check ($FED_RPM_ERROR)" "$C_DIM"
        else
            printf -v detail 'required %d/%d installed · optional %d/%d installed · add-ons %d/%d installed' \
                "$FED_CORE_INSTALLED" "$FED_CORE_TOTAL" \
                "$FED_OPT_INSTALLED" "$FED_OPT_TOTAL" \
                "$FED_ADDON_INSTALLED" "$FED_ADDON_TOTAL"
            ui_kv "Packages:" "$detail"
            print_capped_items "Missing required packages:" 12 "${FED_CORE_MISSING[@]}"
            print_capped_items "Missing optional packages:" 12 "${FED_OPT_MISSING[@]}"
            print_capped_items "Missing add-on packages:" 8 "${FED_ADDON_MISSING[@]}"
        fi
        if [[ -z $TARGET_HOME || ! -d $TARGET_HOME ]]; then
            ui_kv "Security:" "could not check (desktop user home not found)" "$C_DIM"
        else
            printf -v detail 'verified=%d/%d · missing=%d · outdated=%d · unverified=%d' \
                "$FED_PENTEST_PRESENT" "$FED_PENTEST_TOTAL" \
                "${#FED_PENTEST_MISSING[@]}" "${#FED_PENTEST_OUTDATED[@]}" \
                "${#FED_PENTEST_UNMANAGED[@]}"
            ui_kv "Security:" "$detail"
            print_capped_items "Missing security tools:" \
                12 "${FED_PENTEST_MISSING[@]}"
            print_capped_items "Outdated security tools:" \
                12 "${FED_PENTEST_OUTDATED[@]}"
            print_capped_items "Installed without a version record:" \
                12 "${FED_PENTEST_UNMANAGED[@]}"
            printf -v detail '%d/%d verified (Burp, Caido, SecLists, Assetnote, gf, nuclei)' \
                "$FED_DATA_READY" "$FED_DATA_TOTAL"
            ui_kv "Data:" "$detail"
            print_capped_items "Missing or unverified wordlists/data:" \
                12 "${FED_DATA_MISSING[@]}"
        fi
    elif [[ $TARGET == vps ]]; then
        ui_section "VPS packages, security tools & data"
        if [[ -n $VPS_APT_ERROR ]]; then
            ui_kv "Packages:" "could not check ($VPS_APT_ERROR)" "$C_DIM"
        else
            printf -v detail '%d/%d installed · missing=%d' \
                "$VPS_APT_INSTALLED" "$VPS_APT_TOTAL" "${#VPS_APT_MISSING[@]}"
            ui_kv "Packages:" "$detail"
            print_capped_items "Missing packages:" 12 "${VPS_APT_MISSING[@]}"
        fi
        printf -v detail 'verified=%d/%d · present=%d · missing=%d · changed=%d · unverified=%d' \
            "$VPS_TOOL_STAMPED" "$VPS_TOOL_TOTAL" "$VPS_TOOL_PRESENT" \
            "${#VPS_TOOL_MISSING[@]}" "${#VPS_TOOL_STAMP_MISMATCH[@]}" \
            "${#VPS_TOOL_UNSTAMPED[@]}"
        ui_kv "Tools:" "$detail"
        print_capped_items "Missing security tools:" \
            12 "${VPS_TOOL_MISSING[@]}"
        print_capped_items "Changed since install:" \
            12 "${VPS_TOOL_STAMP_MISMATCH[@]}"
        print_capped_items "Installed without a version record:" \
            12 "${VPS_TOOL_UNSTAMPED[@]}"
        printf -v detail '%d/%d verified (SecLists, Assetnote, gf, resolvers, nuclei)' \
            "$VPS_DATA_READY" "$VPS_DATA_TOTAL"
        ui_kv "Data:" "$detail"
        print_capped_items "Missing or unverified wordlists/data:" 12 "${VPS_DATA_MISSING[@]}"
        print_capped_items "Out-of-date wordlists/data:" 12 "${VPS_DATA_STALE[@]}"
        if id -u "$VPS_HUNTER_USER" >/dev/null 2>&1 && [[ -d $VPS_PREFIX ]]; then
            ui_kv "Install:" "user $VPS_HUNTER_USER present · folder $VPS_PREFIX present"
        else
            ui_kv "Install:" "user $VPS_HUNTER_USER or folder $VPS_PREFIX missing (install or repair)" \
                "$C_YEL"
        fi
    fi

    ui_section "Last setup check"
    case $LAST_VERIFY_STATUS in
        PASS)
            if (( LAST_VERIFY_WARN > 0 )); then
                ui_kv "Result:" "$(format_verify_summary)" "$C_YEL"
            else
                ui_kv "Result:" "$(format_verify_summary)" "$C_GREEN"
            fi
            ;;
        FAIL)
            ui_kv "Result:" "$(format_verify_summary)" "$C_RED"
            ;;
        unknown)
            ui_kv "Result:" "could not read the last report · $(short_display_path "$LAST_VERIFY_FILE")" "$C_YEL"
            ;;
        *)
            ui_kv "Result:" "not run yet (open Checks & verification)" "$C_DIM"
            ;;
    esac
    if [[ -n $LAST_VERIFY_FILE ]]; then
        ui_kv "Report:" "$(short_display_path "$LAST_VERIFY_FILE")"
    fi
}

run_fast_scan() {
    refresh_scan_data
    print_fast_scan
}

dashboard_init_context() {
    OS_ID=$(os_release_field ID)
    OS_VERSION_ID=$(os_release_field VERSION_ID)
    OS_PRETTY=$(os_release_field PRETTY_NAME)
    OS_ID_LIKE=$(os_release_field ID_LIKE)
    [[ -n $OS_PRETTY ]] || OS_PRETTY=${OS_ID:-unknown}
    OS_ID=${OS_ID,,}
    OS_ID_LIKE=${OS_ID_LIKE,,}

    TARGET=unsupported
    TARGET_LABEL="unsupported OS"
    case $OS_ID in
        fedora)
            TARGET=fedora
            TARGET_LABEL="Fedora workstation"
            ;;
        debian|ubuntu)
            TARGET=vps
            TARGET_LABEL="Debian/Ubuntu VPS"
            ;;
        *)
            if [[ " $OS_ID_LIKE " == *" debian "* || " $OS_ID_LIKE " == *" ubuntu "* ]]; then
                TARGET=vps
                TARGET_LABEL="Debian/Ubuntu VPS (derivative: ${OS_ID:-unknown})"
            fi
            ;;
    esac

    TARGET_USER_NAME=""
    TARGET_HOME=""
    if TARGET_USER_NAME=$(find_target_user) && [[ -n $TARGET_USER_NAME ]]; then
        TARGET_HOME=$(getent passwd "$TARGET_USER_NAME" | cut -d: -f6 || true)
    fi
    ARCH=$(uname -m)

    load_pins
    load_pentest_script_pins
}
