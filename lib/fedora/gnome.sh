#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/gnome.sh — GNOME gsettings helpers shared by stages 09/10/11
#  (sourced by lib/fedora/common.sh). Set USER_RUN_DBUS=1 in the stage script.
# =============================================================================

gnome_apply_settings() {
    # gnome_apply_settings <schema> <key> <value> [schema key value ...]
    # Applies many gsettings values in one target-user process instead of one
    # runuser/env/gsettings spawn per key. Dry-run prints every entry.
    local schema key value
    (( $# == 0 )) && return 0
    (( $# % 3 == 0 )) || die "gnome_apply_settings: expected schema/key/value triples"
    if (( DRY_RUN )); then
        while (( $# )); do
            schema=$1 key=$2 value=$3
            info "[dry-run] would set ${schema} ${key} = ${value}"
            _log_write "DRYRUN gsettings set ${schema} ${key} ${value}"
            shift 3
        done
        return 0
    fi

    [[ -n ${TARGET_USER:-} && -n ${TARGET_HOME:-} ]] \
        || die "gnome_apply_settings: target user context is not initialized"
    info "Applying $(( $# / 3 )) GSettings value(s) for ${TARGET_USER}"
    run_as_user bash -c '
        set -e
        while (( $# )); do
            schema=$1 key=$2 value=$3
            shift 3
            if ! gsettings set "$schema" "$key" "$value"; then
                echo "gsettings set failed: ${schema} ${key} = ${value}" >&2
                exit 1
            fi
        done
    ' _ "$@"
}

apply_gsettings() {
    # apply_gsettings <schema> <key> <value>
    gnome_apply_settings "$1" "$2" "$3"
}

gnome_enable_extension() {
    # gnome_enable_extension <uuid> — enabled-extensions += uuid, disabled -= uuid
    # Reads both lists and writes both back in one target-user process.
    local uuid=$1 add_json current_enabled current_disabled merged_enabled merged_disabled
    add_json="['${uuid}']"
    if (( DRY_RUN )); then
        info "[dry-run] would add ${uuid} to org.gnome.shell enabled-extensions"
        info "[dry-run] would remove ${uuid} from org.gnome.shell disabled-extensions if present"
        _log_write "DRYRUN enable GNOME Shell extension ${uuid}"
        return 0
    fi
    current_enabled=$(gnome_get_gsettings org.gnome.shell enabled-extensions)
    current_disabled=$(gnome_get_gsettings org.gnome.shell disabled-extensions)
    merged_enabled=$(merge_gsettings_list_value "${current_enabled:-[]}" "$add_json" "[]")
    merged_disabled=$(merge_gsettings_list_value "${current_disabled:-[]}" "[]" "$add_json")
    gnome_apply_settings \
        org.gnome.shell enabled-extensions "$merged_enabled" \
        org.gnome.shell disabled-extensions "$merged_disabled"
}

gnome_merge_extension_lists() {
    # gnome_merge_extension_lists <add-list> <remove-list>
    # Merges required UUIDs into both org.gnome.shell enabled/disabled lists,
    # preserving user-installed entries. Reads both lists first, then applies
    # both values in a single target-user process.
    local enabled_add=$1 disabled_add=$2 merged_enabled merged_disabled
    if (( DRY_RUN )); then
        info "[dry-run] would merge required extensions into org.gnome.shell enabled-extensions (preserving existing user extensions)"
        info "[dry-run] would merge required extensions into org.gnome.shell disabled-extensions (preserving existing user extensions)"
        _log_write "DRYRUN merge GNOME Shell extension lists (preserve existing)"
        return 0
    fi
    merged_enabled=$(merge_extension_list org.gnome.shell enabled-extensions "$enabled_add" "$disabled_add")
    merged_disabled=$(merge_extension_list org.gnome.shell disabled-extensions "$disabled_add" "$enabled_add")
    gnome_apply_settings \
        org.gnome.shell enabled-extensions "$merged_enabled" \
        org.gnome.shell disabled-extensions "$merged_disabled"
}

merge_gsettings_list_value() {
    # merge_gsettings_list_value <current-gvariant-list> <add-json> <remove-json>
    local raw=$1 add_raw=$2 remove_raw=$3
    command -v python3 >/dev/null 2>&1 || die "python3 is required to merge GNOME extension lists."
    python3 - "$raw" "$add_raw" "$remove_raw" <<'PY'
import ast
import sys

raw, add_raw, remove_raw = sys.argv[1], sys.argv[2], sys.argv[3]


def parse(value):
    try:
        items = ast.literal_eval(value)
    except Exception:
        return []
    return [str(item) for item in items] if isinstance(items, list) else []


remove = set(parse(remove_raw))
items = [item for item in parse(raw) if item not in remove]
for item in parse(add_raw):
    if item not in items:
        items.append(item)
print("[" + ", ".join(repr(item) for item in items) + "]")
PY
}

merge_extension_list() {
    # merge_extension_list <schema> <key> <add-list> <remove-list>
    # Preserves user-installed entries while adding/removing required UUIDs.
    local schema=$1 key=$2 add_json=$3 remove_json=$4 current
    current=$(run_as_user_capture gsettings get "$schema" "$key" || true)
    [[ -n $current ]] || current="[]"
    merge_gsettings_list_value "$current" "$add_json" "$remove_json"
}

gnome_merge_gsettings_list() {
    # gnome_merge_gsettings_list <schema> <key> <add-list> <remove-list>
    local schema=$1 key=$2 add_json=$3 remove_json=$4 merged
    merged=$(merge_extension_list "$schema" "$key" "$add_json" "$remove_json")
    apply_gsettings "$schema" "$key" "$merged"
}

gnome_get_gsettings() {
    local schema=$1 key=$2
    run_as_user_capture gsettings get "$schema" "$key" || true
}
