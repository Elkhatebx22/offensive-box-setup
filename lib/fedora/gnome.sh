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

gnome_apply_settings_schemadir() {
    # gnome_apply_settings_schemadir <schema-dir> <schema> <key> <value> [...]
    # Like gnome_apply_settings, for extension-local schemas not present in the
    # system GSettings schema directory.
    local schema_dir=$1
    shift
    (( $# == 0 )) && return 0
    (( $# % 3 == 0 )) \
        || die "gnome_apply_settings_schemadir: expected schema/key/value triples"
    [[ $schema_dir == /* ]] \
        || die "gnome_apply_settings_schemadir: schema directory must be absolute: $schema_dir"
    if (( DRY_RUN )); then
        local schema key value
        while (( $# )); do
            schema=$1 key=$2 value=$3
            info "[dry-run] would set ${schema} ${key} = ${value} (schemas: ${schema_dir})"
            _log_write "DRYRUN gsettings --schemadir ${schema_dir} set ${schema} ${key} ${value}"
            shift 3
        done
        return 0
    fi

    [[ -n ${TARGET_USER:-} && -n ${TARGET_HOME:-} ]] \
        || die "gnome_apply_settings_schemadir: target user context is not initialized"
    [[ -f $schema_dir/gschemas.compiled ]] \
        || die "gnome_apply_settings_schemadir: compiled schema not found: $schema_dir/gschemas.compiled"
    info "Applying $(( $# / 3 )) GSettings value(s) from ${schema_dir} for ${TARGET_USER}"
    run_as_user bash -c '
        set -e
        schema_dir=$1
        shift
        while (( $# )); do
            schema=$1 key=$2 value=$3
            shift 3
            if ! gsettings --schemadir "$schema_dir" set "$schema" "$key" "$value"; then
                echo "gsettings set failed: ${schema} ${key} = ${value} (schemas: ${schema_dir})" >&2
                exit 1
            fi
        done
    ' _ "$schema_dir" "$@"
}

gvariant_string() {
    # Quote a value as a GVariant text-mode string literal.
    local value=$1
    value=${value//\\/\\\\}
    value=${value//\'/\\\'}
    printf "'%s'" "$value"
}

gnome_binding_normalize() {
    # Normalize a GNOME accelerator for conflict comparison: modifier aliases
    # and order are canonicalized and the key name is lowercased.
    local rest=${1,,} tok key
    local ctrl=0 alt=0 shift=0 super=0
    local -a extra=()
    while [[ $rest =~ ^\<([^>]+)\>(.*)$ ]]; do
        tok=${BASH_REMATCH[1]}
        rest=${BASH_REMATCH[2]}
        case $tok in
            primary|ctrl|control) ctrl=1 ;;
            alt|mod1) alt=1 ;;
            shift) shift=1 ;;
            super|mod4) super=1 ;;
            *) extra+=("$tok") ;;
        esac
    done
    key=$rest
    local out=""
    (( ctrl )) && out+='ctrl+'
    (( alt )) && out+='alt+'
    (( shift )) && out+='shift+'
    (( super )) && out+='super+'
    if (( ${#extra[@]} )); then
        for tok in "${extra[@]}"; do out+="${tok}+"; done
    fi
    printf '%s%s\n' "$out" "$key"
}

gnome_binding_is_reserved() {
    # True when a chord collides with stock GNOME, GPaste, Dash to Dock or
    # other keys the repo intentionally leaves alone (docs/gnome-shortcuts.md).
    local norm
    norm=$(gnome_binding_normalize "$1")
    case $norm in
        super+v|super+m|super+q) return 0 ;;
        super+[0-9]|ctrl+super+[0-9]|shift+super+[0-9]) return 0 ;;
        super+left|super+right|super+up|super+down) return 0 ;;
        super+d|super+h|super+l|super+p|super+s|super+a) return 0 ;;
        super+n|super+o|super+space|super+escape) return 0 ;;
        alt+f2|print) return 0 ;;
        ctrl+alt+*) return 0 ;;
    esac
    return 1
}

gnome_custom_keybinding_path() {
    # Stable custom-keybinding path for a repo-managed shortcut id.
    # Underscores only: dconf/GSettings paths must be D-Bus-safe.
    local id=$1
    printf '/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/offensive_box_setup_%s/' "$id"
}

gnome_custom_keybinding_schema() {
    local id=$1
    printf 'org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:%s' \
        "$(gnome_custom_keybinding_path "$id")"
}

gnome_apply_custom_keybindings() {
    # gnome_apply_custom_keybindings <id> <name> <command> <binding> [...]
    # Creates/updates repo-managed custom shortcuts and registers their stable
    # paths in custom-keybindings while preserving every existing user entry.
    (( $# % 4 == 0 )) || die "gnome_apply_custom_keybindings: expected id/name/command/binding groups"
    (( $# > 0 )) || return 0

    local media_schema=org.gnome.settings-daemon.plugins.media-keys
    local id name command binding schema path
    local current merged add_json='[' sep=''
    local -a paths=()

    if (( DRY_RUN )); then
        while (( $# )); do
            id=$1 name=$2 command=$3 binding=$4
            shift 4
            info "[dry-run] would set GNOME custom shortcut '${name}' (${binding}): ${command}"
            _log_write "DRYRUN GNOME custom shortcut ${id}: ${binding} -> ${command}"
        done
        return 0
    fi

    [[ -n ${TARGET_USER:-} && -n ${TARGET_HOME:-} ]] \
        || die "gnome_apply_custom_keybindings: target user context is not initialized"

    while (( $# )); do
        id=$1 name=$2 command=$3 binding=$4
        shift 4
        schema=$(gnome_custom_keybinding_schema "$id")
        path=$(gnome_custom_keybinding_path "$id")
        paths+=("$path")
        gnome_apply_settings \
            "$schema" name "$(gvariant_string "$name")" \
            "$schema" command "$(gvariant_string "$command")" \
            "$schema" binding "$(gvariant_string "$binding")"
    done

    for path in "${paths[@]}"; do
        add_json+="${sep}'${path}'"
        sep=', '
    done
    add_json+=']'

    current=$(gnome_get_gsettings "$media_schema" custom-keybindings || true)
    merged=$(merge_gsettings_list_value "${current:-[]}" "$add_json" "[]")
    apply_gsettings "$media_schema" custom-keybindings "$merged"
}

gnome_apply_run_or_raise_shortcuts() {
    # gnome_apply_run_or_raise_shortcuts <conf-file> <entry> [...]
    # Each entry is a run-or-raise line: shortcut,command,[wm_class],[title].
    # Writes a marked repo-managed block and preserves other user entries.
    local conf=$1
    shift
    (( $# > 0 )) || return 0
    [[ $conf == /* ]] || die "gnome_apply_run_or_raise_shortcuts: config path must be absolute: $conf"
    [[ -L $conf ]] && die "Refusing symlinked run-or-raise config: $conf"
    [[ ! -e $conf || -f $conf ]] \
        || die "run-or-raise config exists and is not a regular file: $conf"

    if (( DRY_RUN )); then
        local entry
        for entry in "$@"; do
            info "[dry-run] would set run-or-raise shortcut: $entry"
            _log_write "DRYRUN run-or-raise shortcut: $entry"
        done
        return 0
    fi

    [[ -n ${TARGET_USER:-} && -n ${TARGET_HOME:-} ]] \
        || die "gnome_apply_run_or_raise_shortcuts: target user context is not initialized"

    local current="" existing merged
    if [[ -f $conf ]]; then
        current=$(run_as_user_capture cat "$conf" || true)
    fi
    merged=$(python3 - "$current" "$@" <<'PY'
import sys

current = sys.argv[1]
entries = list(sys.argv[2:])
begin = "# >>> offensive-box-setup run-or-raise >>>"
end = "# <<< offensive-box-setup run-or-raise <<<"
lines = current.splitlines()

begin_i = end_i = None
for i, line in enumerate(lines):
    if line == begin and begin_i is None:
        begin_i = i
    elif line == end and begin_i is not None:
        end_i = i
        break

if begin_i is not None and end_i is not None:
    out = lines[:begin_i] + [begin, *entries, end] + lines[end_i + 1 :]
else:
    out = list(lines)
    if out and out[-1].strip() != "":
        out.append("")
    out.extend([begin, *entries, end])

sys.stdout.write("\n".join(out) + "\n")
PY
)
    if [[ -f $conf ]]; then
        existing=$(run_as_user_capture cat "$conf" || true)
        if [[ $existing == "$merged" ]]; then
            ok "run-or-raise shortcuts already up to date: $conf"
            return 0
        fi
    fi
    ensure_owned_dir "$(dirname "$conf")"
    install_user_from_stdin "$conf" 0644 <<< "$merged"
    ok "Installed run-or-raise shortcuts: $conf"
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
    value = value.strip()
    if value.startswith("@") and " " in value:
        value = value.split(None, 1)[1]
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
