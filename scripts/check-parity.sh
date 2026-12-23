#!/usr/bin/env bash
# =============================================================================
#  check-parity.sh — compare shared tool pins between the two projects.
#
#  Shared pinned tools (workstation [external] vs VPS tool rows) must match
#  versions, and shared wordlist/template/gf pins in [pins] must match VPS
#  values. Shared tools that exist only as unpinned Fedora RPMs are reported
#  as warnings. Use --strict to fail on those unpinned shared RPMs too.
#
#  Usage: ./scripts/check-parity.sh [--strict]
# =============================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
FEDORA_PENTEST="$ROOT_DIR/manifests/fedora-pentest.ini"
VPS_MANIFEST="$ROOT_DIR/manifests/vps-hunting-server.ini"
STRICT=0

usage() {
    cat <<EOF
Usage: $0 [--strict]

Compares shared tool and data pins between:
  manifests/fedora-pentest.ini and manifests/vps-hunting-server.ini

--strict  exit non-zero when a shared tool is only an unpinned Fedora RPM
EOF
}

while (($#)); do
    case $1 in
        --strict) STRICT=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
    shift
done

[[ -f $FEDORA_PENTEST ]] || { echo "Missing: $FEDORA_PENTEST" >&2; exit 1; }
[[ -f $VPS_MANIFEST ]] || { echo "Missing: $VPS_MANIFEST" >&2; exit 1; }

manifest_lines() {
    local file=$1
    awk '!/^```/ { print }' "$file"
}

section_lines() {
    local file=$1 section=$2
    manifest_lines "$file" | awk -v want="[$section]" '
        { line=$0; sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line) }
        line == "" || line ~ /^#/ { next }
        line ~ /^\[[^]]+\]$/ { in_section = (line == want); next }
        in_section { print line }
    '
}

normalize_version() {
    local v=$1
    v=${v#v}
    printf '%s' "${v,,}"
}

declare -A vps_type=() vps_ver=() vps_apt=() vps_pin=()
declare -A fed_ext_method=() fed_ext_ver=() fed_rpm=() fed_pin=()

# VPS tool rows: 9 tab-separated columns, first three are name/type/version.
while IFS=$'\t' read -r name type version _rest; do
    [[ -z ${name:-} || $name == \#* || -z ${type:-} ]] && continue
    vps_type["$name"]=$type
    vps_ver["$name"]=$version
done < <(manifest_lines "$VPS_MANIFEST")

# VPS apt package names and pinned KEY=value settings.
while IFS= read -r line; do
    [[ -z $line || $line == \#* || $line == *$'\t'* ]] && continue
    if [[ $line == *=* ]]; then
        key=${line%%=*}
        val=${line#*=}
        [[ $key =~ ^[A-Z][A-Z0-9_]*$ ]] && vps_pin["$key"]=$val
    else
        vps_apt["$line"]=1
    fi
done < <(manifest_lines "$VPS_MANIFEST")

# Workstation [external] entries.
while read -r method name rest; do
    [[ -z ${method:-} || $method == \#* ]] && continue
    [[ -n ${name:-} ]] || continue
    rest=${rest:-}
    version=""
    case $method in
        uv)
            [[ $rest == *==* ]] && version="${rest##*==}"
            ;;
        go)
            [[ $rest == *@* ]] && version="${rest##*@}"
            ;;
        release)
            url="${rest%% *}"
            if [[ $url =~ /download/([^/]+)/ ]]; then
                version="${BASH_REMATCH[1]}"
            fi
            ;;
        pytool)
            url="${rest%% *}"
            if [[ $url =~ /archive/([0-9a-f]{40})\.tar\.gz$ ]]; then
                version="${BASH_REMATCH[1]}"
            elif [[ $url =~ /tags/([^/]+)\.tar\.gz$ ]]; then
                version="${BASH_REMATCH[1]}"
            fi
            ;;
        *)
            continue
            ;;
    esac
    fed_ext_method["$name"]=$method
    fed_ext_ver["$name"]=$version
done < <(section_lines "$FEDORA_PENTEST" external)

# Workstation unpinned RPM sections.
for section in web network; do
    while IFS= read -r pkg; do
        [[ -z ${pkg:-} || $pkg == \#* ]] && continue
        fed_rpm["$pkg"]=1
    done < <(section_lines "$FEDORA_PENTEST" "$section")
done

# Workstation pinned data.
while IFS= read -r line; do
    [[ -z $line || $line == \#* || $line != *=* ]] && continue
    key=${line%%=*}
    fed_pin["$key"]=${line#*=}
done < <(section_lines "$FEDORA_PENTEST" pins)

matched=0
mismatches=0
warnings=0
declare -a shared=()
for name in "${!vps_type[@]}"; do
    if [[ -n ${fed_ext_method[$name]:-} || -n ${fed_rpm[$name]:-} ]]; then
        shared+=("$name")
    fi
done

if (( ${#shared[@]} == 0 )); then
    echo "No shared tools found."
    shared_sorted=()
else
    mapfile -t shared_sorted < <(printf '%s\n' "${shared[@]}" | sort)
fi

for name in "${shared_sorted[@]}"; do
    if [[ -n ${fed_ext_method[$name]:-} ]]; then
        fed_ver=${fed_ext_ver[$name]:-}
        if [[ -z $fed_ver ]]; then
            printf 'FAIL  %-18s VPS=%s workstation version could not be parsed\n' \
                "$name" "${vps_ver[$name]}"
            mismatches=$((mismatches + 1))
            continue
        fi
        if [[ ${vps_type[$name]} == gitpy ]]; then
            vps_cmp=${vps_ver[$name],,}
            fed_cmp=${fed_ver,,}
            # jwt_tool commit 3bc7407... is upstream tag v2.3.0; accept either pin.
            if [[ $name == jwt_tool && $vps_cmp == 3bc7407cf2222d6a821dcc19c776e5a1b1cb9a9b \
                && $fed_cmp =~ ^v?2\.3\.0$ ]]; then
                fed_cmp=$vps_cmp
            fi
        else
            vps_cmp=$(normalize_version "${vps_ver[$name]}")
            fed_cmp=$(normalize_version "$fed_ver")
        fi
        if [[ $vps_cmp == "$fed_cmp" ]]; then
            printf 'OK    %-18s %s\n' "$name" "${vps_ver[$name]}"
            matched=$((matched + 1))
        else
            printf 'FAIL  %-18s VPS=%s workstation=%s (%s)\n' \
                "$name" "${vps_ver[$name]}" "$fed_ver" "${fed_ext_method[$name]}"
            mismatches=$((mismatches + 1))
        fi
    elif [[ -n ${fed_rpm[$name]:-} ]]; then
        printf 'WARN  %-18s workstation uses unpinned Fedora RPM; VPS pins %s (%s)\n' \
            "$name" "${vps_ver[$name]}" "${vps_type[$name]}"
        warnings=$((warnings + 1))
    fi
done

# VPS apt packages also present as unpinned Fedora pentest RPMs (for example whatweb).
declare -a apt_shared=()
for pkg in "${!vps_apt[@]}"; do
    if [[ -n ${fed_rpm[$pkg]:-} && -z ${vps_type[$pkg]:-} ]]; then
        apt_shared+=("$pkg")
    fi
done
if (( ${#apt_shared[@]} > 0 )); then
    mapfile -t apt_shared_sorted < <(printf '%s\n' "${apt_shared[@]}" | sort)
    for pkg in "${apt_shared_sorted[@]}"; do
        printf 'WARN  %-18s workstation uses unpinned Fedora RPM; VPS installs %s from apt\n' \
            "$pkg" "$pkg"
        warnings=$((warnings + 1))
    done
fi

# massdns is a pinned VPS source build (not a tool row).
if [[ -n ${vps_pin[MASSDNS_REF]:-} && -n ${fed_rpm[massdns]:-} && -z ${vps_type[massdns]:-} ]]; then
    printf 'WARN  %-18s workstation uses unpinned Fedora RPM; VPS pins %s (gitmake)\n' \
        "massdns" "${vps_pin[MASSDNS_REF]}"
    warnings=$((warnings + 1))
fi

# Shared wordlist/template/gf pins must exist on both sides and match.
SHARED_PIN_KEYS=(
    SECLISTS_URL SECLISTS_TAG SECLISTS_REF
    ASSETNOTE_TAG
    ASSETNOTE_APIROUTES_URL ASSETNOTE_APIROUTES_SHA256
    ASSETNOTE_PARAMS_URL ASSETNOTE_PARAMS_SHA256
    ASSETNOTE_PHP_URL ASSETNOTE_PHP_SHA256
    GF_URL GF_REF
    NUCLEI_TEMPLATES_TAG NUCLEI_TEMPLATES_SHA256
)
pins_checked=0
pin_mismatches=0
echo
echo "Shared pinned data:"
for key in "${SHARED_PIN_KEYS[@]}"; do
    pins_checked=$((pins_checked + 1))
    vps_val=${vps_pin[$key]:-}
    fed_val=${fed_pin[$key]:-}
    if [[ -z $vps_val || -z $fed_val ]]; then
        printf 'FAIL  %-32s missing pin (VPS=%s workstation=%s)\n' \
            "pin:$key" "${vps_val:-<missing>}" "${fed_val:-<missing>}"
        pin_mismatches=$((pin_mismatches + 1))
    elif [[ $fed_val == "$vps_val" ]]; then
        printf 'OK    %-32s %s\n' "pin:$key" "$vps_val"
    else
        printf 'FAIL  %-32s VPS=%s workstation=%s\n' \
            "pin:$key" "$vps_val" "$fed_val"
        pin_mismatches=$((pin_mismatches + 1))
    fi
done

printf '\nSummary: matched=%d mismatches=%d pins_checked=%d pin_mismatches=%d unpinned_shared_rpm=%d\n' \
    "$matched" "$mismatches" "$pins_checked" "$pin_mismatches" "$warnings"
if (( mismatches > 0 || pin_mismatches > 0 || (STRICT && warnings > 0) )); then
    echo "Parity check FAILED." >&2
    exit 1
fi
echo "Parity check passed."
