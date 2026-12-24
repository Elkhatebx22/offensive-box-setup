#!/usr/bin/env bash
# =============================================================================
#  check-updates.sh — read-only comparison of pinned versions with upstream.
#
#  Reads the manifest files in manifests/*.ini and queries upstream
#  registries/repositories to report whether each pin is current. It never
#  writes files, changes configuration, or installs anything.
#
#  Usage: ./scripts/check-updates.sh [--strict]
# =============================================================================
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
FEDORA_PENTEST="$ROOT_DIR/manifests/fedora-pentest.ini"
FEDORA_LOCAL_APPS="$ROOT_DIR/manifests/fedora-local-apps.ini"
VPS_MANIFEST="$ROOT_DIR/manifests/vps-hunting-server.ini"
# shellcheck source=../lib/fedora/local-apps.sh
source "$ROOT_DIR/lib/fedora/local-apps.sh"
STRICT=0
TIMEOUT=20
JOBS=8

usage() {
    cat <<EOF
Usage: $0 [--strict]

Read-only upstream check for pins in manifests/*.ini:
  - Go toolchain and Go modules (proxy.golang.org)
  - Python packages (PyPI) and Ruby gems (RubyGems)
  - GitHub release archives/tags and git commit pins
  - Shared data pins (SecLists, Assetnote, gf, nuclei templates, massdns)
  - Local app pins (Antigravity IDE/App/CLI, GNOME GTK4 Theme Switcher,
    T3 Code, OpenAI Codex CLI, Pi coding agent)

Requires curl and python3 (git is optional for commit pins); network access
is used for read-only lookups. Set GITHUB_TOKEN to raise GitHub API rate
limits. No files are written and nothing is installed.

--strict   exit non-zero when any pin has an update or cannot be checked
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

die() {
    echo "ERROR: $*" >&2
    exit 1
}

for cmd in curl python3 awk grep sed sort; do
    command -v "$cmd" >/dev/null 2>&1 || die "required command not found: $cmd"
done

[[ -f $FEDORA_PENTEST && ! -L $FEDORA_PENTEST ]] || die "missing manifest file: $FEDORA_PENTEST"
[[ -f $FEDORA_LOCAL_APPS && ! -L $FEDORA_LOCAL_APPS ]] || die "missing manifest file: $FEDORA_LOCAL_APPS"
[[ -f $VPS_MANIFEST && ! -L $VPS_MANIFEST ]] || die "missing manifest file: $VPS_MANIFEST"
local_apps_validate_manifest "$FEDORA_LOCAL_APPS" || die "invalid manifest file: $FEDORA_LOCAL_APPS"

local_req() {
    local section=$1 key=$2 val
    val=$(local_app_get "$FEDORA_LOCAL_APPS" "$section" "$key")
    [[ -n $val ]] || die "missing $key in manifest:fedora-local-apps [$section]"
    printf '%s\n' "$val"
}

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

declare -A vps_var=() fed_pin=()
while IFS= read -r line; do
    if [[ $line =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]]; then
        vps_var["${BASH_REMATCH[1]}"]="${BASH_REMATCH[2]}"
    fi
done < <(manifest_lines "$VPS_MANIFEST")

while IFS= read -r line; do
    if [[ $line =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]]; then
        fed_pin["${BASH_REMATCH[1]}"]="${BASH_REMATCH[2]}"
    fi
done < <(section_lines "$FEDORA_PENTEST" pins)

for key in GO_VERSION MASSDNS_URL MASSDNS_REF GF_URL GF_REF \
    SECLISTS_URL SECLISTS_TAG SECLISTS_REF \
    NUCLEI_TEMPLATES_TAG ASSETNOTE_TAG; do
    [[ -n ${vps_var[$key]:-} ]] || die "missing $key in manifest:vps-hunting-server"
done
for key in GF_REF SECLISTS_TAG ASSETNOTE_TAG NUCLEI_TEMPLATES_TAG; do
    [[ -n ${fed_pin[$key]:-} ]] || die "missing $key in manifest:fedora-pentest [pins]"
done

github_slug_from_url() {
    local url=$1
    [[ $url == *github.com/* ]] || return 1
    url=${url#*github.com/}
    url=${url%%\?*}
    url=${url%%#*}
    local owner rest repo
    owner=${url%%/*}
    rest=${url#*/}
    repo=${rest%%/*}
    repo=${repo%.git}
    [[ -n $owner && -n $repo ]] || return 1
    printf '%s/%s' "$owner" "$repo"
}

go_module_root() {
    local module=$1
    module=${module%@*}
    module=${module%%/cmd/*}
    printf '%s' "$module"
}

go_proxy_escape() {
    local path=$1 out="" i c
    for ((i = 0; i < ${#path}; i++)); do
        c=${path:i:1}
        if [[ $c =~ [A-Z] ]]; then
            out+="!${c,,}"
        else
            out+="$c"
        fi
    done
    printf '%s' "$out"
}

declare -a SPEC_ORDER=()
declare -A SPEC_IDX=() SPEC_SECTION=() SPEC_NAME=() SPEC_KIND=() \
    SPEC_TARGET=() SPEC_PINNED=() SPEC_ORIGINS=()

add_spec() {
    local idx=$1 section=$2 name=$3 kind=$4 target=$5 pinned=$6 origin=$7
    local key="${kind}|${target,,}|${pinned,,}"
    if [[ -z ${SPEC_NAME[$key]:-} ]]; then
        SPEC_IDX["$key"]=$idx
        SPEC_SECTION["$key"]=$section
        SPEC_NAME["$key"]=$name
        SPEC_KIND["$key"]=$kind
        SPEC_TARGET["$key"]=$target
        SPEC_PINNED["$key"]=$pinned
        SPEC_ORIGINS["$key"]=$origin
        SPEC_ORDER+=("$key")
    else
        case ",${SPEC_ORIGINS[$key]}," in
            *",$origin,"*) ;;
            *) SPEC_ORIGINS["$key"]="${SPEC_ORIGINS[$key]}+${origin}" ;;
        esac
    fi
}

# 1. Core pins.
add_spec 1 "Core pins" "Go toolchain" "go-toolchain" "go.dev" \
    "${vps_var[GO_VERSION]}" "VPS"

# VPS manifest: tool rows, commit pins, and data pins.
while IFS=$'\t' read -r name type version source _rest; do
    [[ -z ${name:-} || $name == \#* || -z ${type:-} ]] && continue
    [[ -z ${version:-} || -z ${source:-} ]] && continue
    case $type in
        go)
            add_spec 2 "Go modules" "$name" "go" \
                "$(go_module_root "$source")" "$version" "VPS"
            ;;
        pipx)
            add_spec 3 "Python packages" "$name" "pypi" "$source" "$version" "VPS"
            ;;
        gem)
            add_spec 4 "Ruby gems" "$name" "gem" "$source" "$version" "VPS"
            ;;
        gitpy)
            if slug=$(github_slug_from_url "$source"); then
                add_spec 6 "Git commits" "$name" "git-head" \
                    "https://github.com/$slug" "$version" "VPS"
            fi
            ;;
    esac
done < <(manifest_lines "$VPS_MANIFEST")

# Workstation [external] entries.
while read -r method name rest; do
    [[ -z ${method:-} || $method == \#* || -z ${name:-} ]] && continue
    rest=${rest:-}
    case $method in
        uv)
            [[ $rest == *==* ]] || continue
            add_spec 3 "Python packages" "$name" "pypi" \
                "${rest%%==*}" "${rest#*==}" "workstation"
            ;;
        go)
            [[ $rest == *@* ]] || continue
            add_spec 2 "Go modules" "$name" "go" \
                "$(go_module_root "${rest%@*}")" "${rest##*@}" "workstation"
            ;;
        release)
            url=${rest%% *}
            if [[ $url =~ ^https://github\.com/([^/]+/[^/]+)/releases/download/([^/]+)/ ]]; then
                add_spec 5 "Release archives" "$name" "release" \
                    "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "workstation"
            fi
            ;;
        pytool)
            url=${rest%% *}
            if [[ $url =~ ^https://github\.com/([^/]+/[^/]+)/archive/([0-9a-f]{40})\.tar\.gz$ ]]; then
                add_spec 6 "Git commits" "$name" "git-head" \
                    "https://github.com/${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "workstation"
            fi
            ;;
    esac
done < <(section_lines "$FEDORA_PENTEST" external)

# Shared data and commit pins.
if slug=$(github_slug_from_url "${vps_var[MASSDNS_URL]}"); then
    add_spec 7 "Pinned data" "massdns" "git-head" \
        "https://github.com/$slug" "${vps_var[MASSDNS_REF]}" "VPS"
fi
if slug=$(github_slug_from_url "${vps_var[GF_URL]}"); then
    add_spec 7 "Pinned data" "gf patterns" "git-head" \
        "https://github.com/$slug" "${vps_var[GF_REF]}" "VPS"
    add_spec 7 "Pinned data" "gf patterns" "git-head" \
        "https://github.com/$slug" "${fed_pin[GF_REF]}" "workstation"
fi
add_spec 7 "Pinned data" "SecLists" "github-release" "danielmiessler/SecLists" \
    "${vps_var[SECLISTS_TAG]}" "VPS"
add_spec 7 "Pinned data" "SecLists" "github-release" "danielmiessler/SecLists" \
    "${fed_pin[SECLISTS_TAG]}" "workstation"
add_spec 7 "Pinned data" "nuclei templates" "github-release" \
    "projectdiscovery/nuclei-templates" "${vps_var[NUCLEI_TEMPLATES_TAG]}" "VPS"
add_spec 7 "Pinned data" "nuclei templates" "github-release" \
    "projectdiscovery/nuclei-templates" "${fed_pin[NUCLEI_TEMPLATES_TAG]}" "workstation"
add_spec 7 "Pinned data" "Assetnote wordlists" "assetnote-date" "assetnote-cdn" \
    "${vps_var[ASSETNOTE_TAG]}" "VPS"
add_spec 7 "Pinned data" "Assetnote wordlists" "assetnote-date" "assetnote-cdn" \
    "${fed_pin[ASSETNOTE_TAG]}" "workstation"

# Local app pins (manifests/fedora-local-apps.ini).
raw_github_slug() {
    local url=$1
    if [[ $url =~ ^https://raw\.githubusercontent\.com/([^/]+/[^/]+)/[0-9a-f]{40}/ ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
    else
        return 1
    fi
}

antigravity_ide_version=$(local_req antigravity-ide version)
antigravity_app_version=$(local_req antigravity-app version)
agy_version=$(local_req agy version)
gtk4_version=$(local_req gnome-gtk4-theme-switcher version)
gtk4_script_url=$(local_req gnome-gtk4-theme-switcher script_url)
t3_version=$(local_req t3-code version)
t3_appimage_url=$(local_req t3-code appimage_url)
codex_version=$(local_req codex version)
pi_version=$(local_req pi version)
pi_metadata_url=$(local_req pi metadata_url)
pi_latest_url="${pi_metadata_url%/*}/latest"

if ! gtk4_slug=$(raw_github_slug "$gtk4_script_url"); then
    die "gnome-gtk4-theme-switcher script_url is not a pinned raw GitHub URL"
fi
if ! t3_slug=$(github_slug_from_url "$t3_appimage_url"); then
    die "t3-code appimage_url is not a GitHub URL"
fi

add_spec 8 "Local apps" "Antigravity IDE" "antigravity-download" \
    "antigravity/stable" "$antigravity_ide_version" "local-apps"
add_spec 8 "Local apps" "Antigravity App" "antigravity-download" \
    "antigravity-hub" "$antigravity_app_version" "local-apps"
add_spec 8 "Local apps" "Antigravity CLI (agy)" "antigravity-cli" \
    "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_amd64.json" \
    "$agy_version" "local-apps"
add_spec 8 "Local apps" "GNOME GTK4 Theme Switcher" "git-head" \
    "https://github.com/$gtk4_slug" "$gtk4_version" "local-apps"
add_spec 8 "Local apps" "T3 Code" "github-release" \
    "$t3_slug" "$t3_version" "local-apps"
add_spec 8 "Local apps" "OpenAI Codex CLI" "codex-release" \
    "openai/codex" "$codex_version" "local-apps"
add_spec 8 "Local apps" "Pi coding agent" "json-version" \
    "$pi_latest_url" "$pi_version" "local-apps"

normalize_value() {
    local kind=$1 value=$2
    value=${value,,}
    case $kind in
        go | pypi | gem | release | github-release | codex-release)
            value=${value#v}
            ;;
        go-toolchain)
            value=${value#v}
            value=${value#go}
            ;;
    esac
    printf '%s' "$value"
}

github_api_get() {
    local endpoint=$1
    local -a curl_args=(-fsS --max-time "$TIMEOUT" -H "Accept: application/vnd.github+json")
    if [[ -n ${GITHUB_TOKEN:-} ]]; then
        curl_args+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
    fi
    curl "${curl_args[@]}" "$endpoint" 2>/dev/null
}

emit_result() {
    local idx=$1 section=$2 name=$3 status=$4 pinned=$5 latest=$6 origins=$7 note=${8:-}
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$idx" "$section" "$name" "$status" "$pinned" "$latest" "$origins" "$note"
}

probe_one() {
    local idx=$1 section=$2 name=$3 kind=$4 target=$5 pinned=$6 origins=$7
    local latest="" note="" status=UNKNOWN body="" slug=""
    local JSON_VERSION='import json,sys
try:
    data = json.load(sys.stdin)
    print(data["info"]["version"])
except Exception:
    pass'
    local JSON_TAG='import json,sys
try:
    data = json.load(sys.stdin)
    print(data.get("tag_name", ""))
except Exception:
    pass'
    local PY_ANTIGRAVITY='import re,sys
body = sys.stdin.read()
pat = re.escape(sys.argv[1]) + r"/([0-9][0-9A-Za-z._-]*)/"
vals = sorted(set(re.findall(pat, body)))
print(vals[-1] if vals else "")'
    local PY_AGY_BUILD='import json,re,sys
try:
    data = json.load(sys.stdin)
except Exception:
    raise SystemExit
match = re.search(r"/antigravity-cli/([^/]+)/", data.get("url", ""))
print(match.group(1) if match else data.get("version", ""))'

    case $kind in
        go-toolchain)
            if body=$(curl -fsS --max-time "$TIMEOUT" "https://go.dev/VERSION?m=text" 2>/dev/null); then
                latest=${body%%$'\n'*}
                latest=${latest#go}
            else
                note="go.dev query failed"
            fi
            ;;
        go)
            local escaped
            escaped=$(go_proxy_escape "$target")
            if body=$(curl -fsS --max-time "$TIMEOUT" \
                "https://proxy.golang.org/${escaped}/@latest" 2>/dev/null); then
                latest=$(printf '%s' "$body" | python3 -c \
                    'import json,sys
try:
    print(json.load(sys.stdin).get("Version", ""))
except Exception:
    pass' 2>/dev/null || true)
            else
                note="go proxy query failed"
            fi
            ;;
        pypi)
            if body=$(curl -fsS --max-time "$TIMEOUT" \
                "https://pypi.org/pypi/${target}/json" 2>/dev/null); then
                latest=$(printf '%s' "$body" | python3 -c "$JSON_VERSION" 2>/dev/null || true)
            else
                note="PyPI query failed"
            fi
            ;;
        gem)
            if body=$(curl -fsS --max-time "$TIMEOUT" \
                "https://rubygems.org/api/v1/gems/${target}.json" 2>/dev/null); then
                latest=$(printf '%s' "$body" | python3 -c \
                    'import json,sys
try:
    print(json.load(sys.stdin).get("version", ""))
except Exception:
    pass' 2>/dev/null || true)
            else
                note="RubyGems query failed"
            fi
            ;;
        release | github-release)
            if body=$(github_api_get "https://api.github.com/repos/${target}/releases/latest"); then
                latest=$(printf '%s' "$body" | python3 -c "$JSON_TAG" 2>/dev/null || true)
            else
                note="GitHub API query failed"
            fi
            ;;
        git-head)
            if command -v git >/dev/null 2>&1; then
                if command -v timeout >/dev/null 2>&1; then
                    latest=$(env GIT_TERMINAL_PROMPT=0 timeout 25 \
                        git ls-remote "$target" HEAD 2>/dev/null \
                        | awk 'NR == 1 { print $1; exit }' || true)
                else
                    latest=$(env GIT_TERMINAL_PROMPT=0 \
                        git ls-remote "$target" HEAD 2>/dev/null \
                        | awk 'NR == 1 { print $1; exit }' || true)
                fi
            fi
            if [[ -z $latest ]]; then
                if slug=$(github_slug_from_url "$target" 2>/dev/null); then
                    if body=$(github_api_get "https://api.github.com/repos/${slug}/commits?per_page=1"); then
                        latest=$(printf '%s' "$body" | python3 -c \
                            'import json,sys
try:
    print(json.load(sys.stdin)[0]["sha"])
except Exception:
    pass' 2>/dev/null || true)
                    fi
                fi
            fi
            if [[ -z $latest ]]; then
                note="repository query failed"
            fi
            ;;
        assetnote-date)
            if body=$(curl -fsS --max-time "$TIMEOUT" \
                "https://wordlists-cdn.assetnote.io/data/automated/" 2>/dev/null); then
                latest=$(printf '%s' "$body" \
                    | grep -oE 'httparchive_apiroutes_[0-9]{4}_[0-9]{2}_[0-9]{2}\.txt' \
                    | sed -E 's/.*_([0-9]{4})_([0-9]{2})_([0-9]{2})\.txt/\1-\2-\3/' \
                    | sort -u | tail -n 1 || true)
            else
                note="Assetnote CDN query failed"
            fi
            ;;
        antigravity-download)
            if body=$(curl -fsS --max-time "$TIMEOUT" \
                "https://antigravity.google/download/" 2>/dev/null); then
                latest=$(printf '%s' "$body" \
                    | python3 -c "$PY_ANTIGRAVITY" "$target" 2>/dev/null || true)
            else
                note="Antigravity download page query failed"
            fi
            ;;
        antigravity-cli)
            if body=$(curl -fsS --max-time "$TIMEOUT" "$target" 2>/dev/null); then
                latest=$(printf '%s' "$body" \
                    | python3 -c "$PY_AGY_BUILD" 2>/dev/null || true)
            else
                note="Antigravity CLI manifest query failed"
            fi
            ;;
        codex-release)
            if body=$(github_api_get "https://api.github.com/repos/${target}/releases/latest"); then
                latest=$(printf '%s' "$body" | python3 -c "$JSON_TAG" 2>/dev/null || true)
                latest=${latest#rust-v}
            else
                note="GitHub API query failed"
            fi
            ;;
        json-version)
            if body=$(curl -fsS --max-time "$TIMEOUT" "$target" 2>/dev/null); then
                latest=$(printf '%s' "$body" | python3 -c \
                    'import json,sys
try:
    print(json.load(sys.stdin).get("version", ""))
except Exception:
    pass' 2>/dev/null || true)
            else
                note="JSON release query failed"
            fi
            ;;
        *)
            note="unsupported check kind"
            ;;
    esac

    if [[ -n $latest ]]; then
        if [[ $(normalize_value "$kind" "$pinned") == $(normalize_value "$kind" "$latest") ]]; then
            status=OK
        else
            status=UPDATE
        fi
    else
        status=UNKNOWN
        [[ -n $note ]] || note="upstream version unavailable"
    fi

    local show_pinned=$pinned show_latest=${latest:-?}
    if [[ $kind == git-head ]]; then
        show_pinned=${pinned:0:12}
        if [[ -n $latest ]]; then
            show_latest=${latest:0:12}
        fi
    fi
    emit_result "$idx" "$section" "$name" "$status" \
        "$show_pinned" "$show_latest" "$origins" "$note"
}

run_probes() {
    local running=0 key
    for key in "${SPEC_ORDER[@]}"; do
        (
            probe_one "${SPEC_IDX[$key]}" "${SPEC_SECTION[$key]}" \
                "${SPEC_NAME[$key]}" "${SPEC_KIND[$key]}" \
                "${SPEC_TARGET[$key]}" "${SPEC_PINNED[$key]}" \
                "${SPEC_ORIGINS[$key]}" \
                || emit_result "${SPEC_IDX[$key]}" "${SPEC_SECTION[$key]}" \
                    "${SPEC_NAME[$key]}" UNKNOWN "${SPEC_PINNED[$key]}" "?" \
                    "${SPEC_ORIGINS[$key]}" "probe error"
        ) &
        running=$((running + 1))
        if (( running >= JOBS )); then
            wait -n || true
            running=$((running - 1))
        fi
    done
    wait || true
}

declare -a RESULTS=()
mapfile -t RESULTS < <(run_probes | sort -t $'\t' -k1,1n -k2,2 -k3,3)

current_section=""
ok_count=0
update_count=0
unknown_count=0
declare -a update_list=()

for line in "${RESULTS[@]}"; do
    IFS=$'\t' read -r _idx section name status pinned latest origins note <<< "$line"
    if [[ $section != "$current_section" ]]; then
        [[ -n $current_section ]] && echo
        printf '== %s ==\n' "$section"
        current_section=$section
    fi
    label=$name
    [[ -n $origins ]] && label="$name [$origins]"
    case $status in
        OK) ok_count=$((ok_count + 1)) ;;
        UPDATE)
            update_count=$((update_count + 1))
            update_list+=("$label: $pinned -> $latest")
            ;;
        *)
            unknown_count=$((unknown_count + 1))
            ;;
    esac
    suffix=""
    [[ -n $note ]] && suffix=" ($note)"
    printf '%-7s %-42s %-38s latest %s%s\n' \
        "$status" "$label" "$pinned" "$latest" "$suffix"
done

echo
printf 'Summary: checked=%d ok=%d updates=%d unknown=%d\n' \
    "$((ok_count + update_count + unknown_count))" "$ok_count" "$update_count" "$unknown_count"
if (( update_count > 0 )); then
    echo "Updates available (edit pins deliberately, refresh hashes/locks, then run ./scripts/check-parity.sh):"
    printf '  - %s\n' "${update_list[@]}"
fi
if (( unknown_count > 0 )); then
    echo "Some upstream checks could not be completed (network/API/parse); re-run later."
fi
echo "Read-only check complete: no files were written and nothing was installed."

if (( STRICT && (update_count > 0 || unknown_count > 0) )); then
    exit 1
fi
