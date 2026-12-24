#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/audit.sh — implementation for scripts/fedora/audit-apps.sh
#  Sourced by the CLI wrapper (and by tests that source audit-apps.sh).
# =============================================================================
if [[ -z ${ROOT_DIR:-} ]]; then
    _AUDIT_LIB_SOURCE="${BASH_SOURCE[0]}"
    ROOT_DIR="$(cd "$(dirname "$(readlink -f "$_AUDIT_LIB_SOURCE")")/../.." && pwd)"
fi

USER_APPS_FILE="${FEDORA_AUDIT_USER_APPS:-$ROOT_DIR/manifests/fedora-user-apps.ini}"
PENTEST_FILE="${FEDORA_AUDIT_PENTEST:-$ROOT_DIR/manifests/fedora-pentest.ini}"
LOCAL_APPS_FILE="${FEDORA_AUDIT_LOCAL_APPS:-$ROOT_DIR/manifests/fedora-local-apps.ini}"
AUDIT_HOME="${AUDIT_HOME:-$HOME}"
OPT_DIR="${AUDIT_OPT_DIR:-/opt}"
SYSTEM_BIN_DIR="${AUDIT_SYSTEM_BIN_DIR:-/usr/local/bin}"
HISTORY_DB="${FEDORA_AUDIT_HISTORY_DB:-/usr/lib/sysimage/libdnf5/transaction_history.sqlite}"
SYSTEM_DESKTOP_DIRS=()
read -r -a SYSTEM_DESKTOP_DIRS <<< "${AUDIT_SYSTEM_DESKTOP_DIRS:-/usr/share/applications /usr/local/share/applications}"

STRICT=0
CHECK_FLATPAK=1
CHECK_LOCAL=1
VERBOSE=0

CORE_SECTIONS=(media rpm fonts dev kvm system shell clipboard memory)
OPTIONAL_SECTIONS=(gnome-appearance dev-optional dev-lms)
PENTEST_RPM_SECTIONS=(web network)
ADDON_SECTIONS=(hyprland hyprland-login nvidia-620 nvidia-580 nvidia-470xx)

# RPMs installed by opt-in scripts without being listed in a manifest section
# (see scripts/fedora/06-extra-apps.sh, 01-repos-media.sh, 07-spicetify.sh,
# 08-pentest.sh, and scripts/harden-ssh.sh).
SCRIPT_INSTALLED_RPMS=(
    code
    tailscale
    dnf5-plugins
    dnf-plugins-core
    dnf5-plugin-automatic
    curl
    rpmfusion-free-release
    rpmfusion-nonfree-release
    rpmfusion-free-release-tainted
    rpmfusion-nonfree-release-tainted
    rpmfusion-free-appstream-data
    rpmfusion-nonfree-appstream-data
)

# Fedora Workstation 45 default GNOME desktop packages: installed by the
# Workstation image itself, so they are not expected in the setup manifests.
BASE_DESKTOP_RPMS=(
    anaconda-live
    anaconda-webui
    baobab
    decibels
    evolution-data-server
    gcr3
    geoclue2
    gnome-bluetooth
    gnome-browser-connector
    gnome-calendar
    gnome-characters
    gnome-clocks
    gnome-color-manager
    gnome-connections
    gnome-contacts
    gnome-control-center
    gnome-disk-utility
    gnome-font-viewer
    gnome-initial-setup
    gnome-logs
    gnome-maps
    gnome-online-accounts
    gnome-shell
    gnome-software
    gnome-system-monitor
    gnome-text-editor
    gnome-tour
    gnome-user-share
    gnome-weather
    ibus
    ibus-anthy
    ibus-chewing
    ibus-hangul
    ibus-libpinyin
    ibus-m17n
    ibus-panel
    ibus-setup
    ibus-typing-booster
    kf6-kguiaddons
    malcontent-control
    mediawriter
    oo7-portal
    orca
    ptyxis
    rygel
    showtime
    simple-scan
    snapshot
    sushi
    tecla
    xdg-desktop-portal-gnome
    xdg-user-dirs-gtk
    yelp
    zenity
)

# Desktop-entry owners that are helper/dependency packages of declared or base
# components rather than standalone apps picked by the user.
DEPENDENCY_ONLY_RPMS=(
    xfce4-panel # dependency of declared Thunar in [hyprland]
)

# User-local binaries created by the setup scripts (in addition to [external]).
MANAGED_LOCAL_BINS=(
    kitty
    kitten
    vencord-installer
    burpsuite
    caido
    caido-cli
    nuclei
    mitmdump
    mitmweb
)

# Managed local desktop entry filenames written/created by the setup scripts.
MANAGED_LOCAL_DESKTOPS=(
    caido.desktop
    kitty.desktop
    install4j_*-BurpSuite.desktop
)

# Managed ~/.local/opt directory names created by the setup scripts.
MANAGED_LOCAL_APP_DIRS=(
    burpsuite
    caido-desktop
)

# ---------- globals populated by the collectors ----------
declare -A INSTALLED_RPM_SET=()
declare -A DECLARED_RPM_SET=()
declare -A DECLARED_SOURCE_RPMS=()
declare -A PROVIDER_SOURCE=()
declare -A BASE_DESKTOP_RPM_SET=()
declare -A DEPENDENCY_ONLY_RPM_SET=()

declare -a CORE_RPMS=()
declare -a OPTIONAL_RPMS=()
declare -a ADDON_RPMS=()
declare -a DECLARED_RPMS=()
declare -a DECLARED_FLATPAKS=()
declare -a DECLARED_EXTERNAL_TOOLS=()

declare -a MANIFEST_LOCAL_BINS=()
declare -a MANIFEST_LOCAL_DESKTOPS=()
declare -a MANIFEST_LOCAL_APP_DIRS=()
declare -a MANIFEST_LOCAL_APPIMAGES=()
declare -a MANIFEST_SYSTEM_BINS=()
declare -a MANIFEST_SYSTEM_DESKTOPS=()
declare -a MANIFEST_SYSTEM_OPT_DIRS=()
declare -A MANIFEST_LOCAL_BIN_SET=()
declare -A MANIFEST_LOCAL_DESKTOP_SET=()
declare -A MANIFEST_LOCAL_APP_DIR_SET=()
declare -A MANIFEST_LOCAL_APPIMAGE_SET=()
declare -A MANIFEST_SYSTEM_BIN_SET=()
declare -A MANIFEST_SYSTEM_DESKTOP_SET=()
declare -A MANIFEST_SYSTEM_OPT_DIR_SET=()
LOCAL_APPS_LOADED=0

declare -a INSTALLED_DESKTOP_RPMS=()
declare -a EXTRA_DESKTOP_RPMS=()
declare -a BASE_DESKTOP_FOUND=()
declare -a DEPENDENCY_ONLY_FOUND=()
declare -a COVERED_DESKTOP_RPMS=()
declare -a UNOWNED_SYSTEM_DESKTOPS=()

declare -a EXTRA_USER_RPMS=()
declare -a UNDECLARED_FLATPAKS=()
declare -a MISSING_FLATPAKS=()
declare -a MISSING_CORE=()
declare -a MISSING_EXTERNAL_TOOLS=()
declare -A SECTION_MISSING=()

declare -a UNMANAGED_DESKTOP_ENTRIES=()
declare -a UNMANAGED_BINS=()
declare -a UNMANAGED_SYSTEM_BINS=()
declare -a UNMANAGED_APPIMAGES=()
declare -a UNMANAGED_APP_DIRS=()

FLATPAK_UNAVAILABLE=0
HISTORY_UNAVAILABLE=0

usage() {
    cat <<EOF
Usage: ./scripts/fedora/audit-apps.sh [options]

Read-only audit of installed apps against manifests/fedora-user-apps.ini,
manifests/fedora-pentest.ini, and the opt-in Fedora setup scripts.

Options:
  --strict      Exit non-zero when drift is found (undeclared apps or missing
                core packages).
  --no-flatpak  Skip the Flatpak app comparison.
  --no-local    Skip the user-local app/tool scan.
  --verbose     Show Fedora Workstation base packages and optional-section
                missing package lists.
  -h, --help    Show this help.

Environment overrides (used by the test suite):
  FEDORA_AUDIT_USER_APPS      Path to fedora-user-apps.ini
  FEDORA_AUDIT_PENTEST        Path to fedora-pentest.ini
  FEDORA_AUDIT_LOCAL_APPS     Path to fedora-local-apps.ini
  FEDORA_AUDIT_HISTORY_DB     Path to dnf5 transaction_history.sqlite
  AUDIT_HOME                  Home directory to scan for user-local apps
  AUDIT_SYSTEM_DESKTOP_DIRS   Space-separated dirs of system .desktop files
  AUDIT_OPT_DIR               Directory scanned for unowned app dirs (default /opt)
  AUDIT_SYSTEM_BIN_DIR        Directory scanned for unowned system bins (default /usr/local/bin)
EOF
}

section_pkgs() {
    # section_pkgs <manifest> <section>
    read_pkg_section "$1" "$2"
}

init_static_sets() {
    local p
    BASE_DESKTOP_RPM_SET=()
    for p in "${BASE_DESKTOP_RPMS[@]}"; do
        BASE_DESKTOP_RPM_SET["$p"]=1
    done
    DEPENDENCY_ONLY_RPM_SET=()
    for p in "${DEPENDENCY_ONLY_RPMS[@]}"; do
        DEPENDENCY_ONLY_RPM_SET["$p"]=1
    done
}

collect_installed_rpms() {
    INSTALLED_RPM_SET=()
    local name
    while IFS= read -r name; do
        if [[ -n $name ]]; then
            INSTALLED_RPM_SET["$name"]=1
        fi
    done < <(rpm -qa --qf '%{NAME}\n' 2>/dev/null | sort -u)
}

collect_declared() {
    local sec p name

    CORE_RPMS=()
    OPTIONAL_RPMS=()
    ADDON_RPMS=()
    DECLARED_RPMS=()
    DECLARED_FLATPAKS=()
    DECLARED_EXTERNAL_TOOLS=()
    DECLARED_RPM_SET=()

    for sec in "${CORE_SECTIONS[@]}"; do
        while IFS= read -r p; do
            [[ -n $p ]] || continue
            CORE_RPMS+=("$p")
            if [[ -z ${DECLARED_RPM_SET[$p]:-} ]]; then
                DECLARED_RPM_SET["$p"]=1
                DECLARED_RPMS+=("$p")
            fi
        done < <(section_pkgs "$USER_APPS_FILE" "$sec")
    done

    for sec in "${OPTIONAL_SECTIONS[@]}"; do
        while IFS= read -r p; do
            [[ -n $p ]] || continue
            OPTIONAL_RPMS+=("$p")
            if [[ -z ${DECLARED_RPM_SET[$p]:-} ]]; then
                DECLARED_RPM_SET["$p"]=1
                DECLARED_RPMS+=("$p")
            fi
        done < <(section_pkgs "$USER_APPS_FILE" "$sec")
    done

    for sec in "${PENTEST_RPM_SECTIONS[@]}"; do
        while IFS= read -r p; do
            [[ -n $p ]] || continue
            OPTIONAL_RPMS+=("$p")
            if [[ -z ${DECLARED_RPM_SET[$p]:-} ]]; then
                DECLARED_RPM_SET["$p"]=1
                DECLARED_RPMS+=("$p")
            fi
        done < <(section_pkgs "$PENTEST_FILE" "$sec")
    done

    for sec in "${ADDON_SECTIONS[@]}"; do
        while IFS= read -r p; do
            [[ -n $p ]] || continue
            ADDON_RPMS+=("$p")
            if [[ -z ${DECLARED_RPM_SET[$p]:-} ]]; then
                DECLARED_RPM_SET["$p"]=1
                DECLARED_RPMS+=("$p")
            fi
        done < <(section_pkgs "$USER_APPS_FILE" "$sec")
    done

    for p in "${SCRIPT_INSTALLED_RPMS[@]}"; do
        if [[ -z ${DECLARED_RPM_SET[$p]:-} ]]; then
            DECLARED_RPM_SET["$p"]=1
            DECLARED_RPMS+=("$p")
        fi
    done

    while IFS= read -r p; do
        if [[ -n $p ]]; then
            DECLARED_FLATPAKS+=("$p")
        fi
    done < <(section_pkgs "$USER_APPS_FILE" flatpak)

    while IFS= read -r line; do
        [[ -n $line ]] || continue
        read -r _ name _ <<< "$line"
        if [[ -n ${name:-} ]]; then
            DECLARED_EXTERNAL_TOOLS+=("$name")
        fi
    done < <(section_pkgs "$PENTEST_FILE" external)
}

load_local_manifest_ownership() {
    # Populate manifest ownership sets from manifests/fedora-local-apps.ini.
    local sec word p
    MANIFEST_LOCAL_BINS=()
    MANIFEST_LOCAL_DESKTOPS=()
    MANIFEST_LOCAL_APP_DIRS=()
    MANIFEST_LOCAL_APPIMAGES=()
    MANIFEST_SYSTEM_BINS=()
    MANIFEST_SYSTEM_DESKTOPS=()
    MANIFEST_SYSTEM_OPT_DIRS=()
    MANIFEST_LOCAL_BIN_SET=()
    MANIFEST_LOCAL_DESKTOP_SET=()
    MANIFEST_LOCAL_APP_DIR_SET=()
    MANIFEST_LOCAL_APPIMAGE_SET=()
    MANIFEST_SYSTEM_BIN_SET=()
    MANIFEST_SYSTEM_DESKTOP_SET=()
    MANIFEST_SYSTEM_OPT_DIR_SET=()
    LOCAL_APPS_LOADED=1
    [[ -f $LOCAL_APPS_FILE ]] || return 0
    local_apps_validate_manifest "$LOCAL_APPS_FILE" \
        || die "Invalid local-apps manifest: $LOCAL_APPS_FILE"
    while IFS= read -r p; do
        [[ -n $p ]] || continue
        if [[ -z ${DECLARED_RPM_SET[$p]:-} ]]; then
            DECLARED_RPM_SET["$p"]=1
            DECLARED_RPMS+=("$p")
        fi
    done < <(section_pkgs "$LOCAL_APPS_FILE" deps)
    while IFS= read -r sec; do
        [[ -n $sec ]] || continue
        while IFS= read -r word; do
            [[ -n $word ]] || continue
            MANIFEST_LOCAL_BINS+=("$word")
            MANIFEST_LOCAL_BIN_SET["$word"]=1
        done < <(local_app_words "$LOCAL_APPS_FILE" "$sec" bins)
        while IFS= read -r word; do
            [[ -n $word ]] || continue
            MANIFEST_LOCAL_DESKTOPS+=("$word")
            MANIFEST_LOCAL_DESKTOP_SET["$word"]=1
        done < <(local_app_words "$LOCAL_APPS_FILE" "$sec" desktops)
        while IFS= read -r word; do
            [[ -n $word ]] || continue
            MANIFEST_LOCAL_APP_DIRS+=("$word")
            MANIFEST_LOCAL_APP_DIR_SET["$word"]=1
        done < <(local_app_words "$LOCAL_APPS_FILE" "$sec" app_dirs)
        while IFS= read -r word; do
            [[ -n $word ]] || continue
            MANIFEST_LOCAL_APPIMAGES+=("$word")
            MANIFEST_LOCAL_APPIMAGE_SET["$word"]=1
        done < <(local_app_words "$LOCAL_APPS_FILE" "$sec" appimages)
        while IFS= read -r word; do
            [[ -n $word ]] || continue
            MANIFEST_SYSTEM_BINS+=("$word")
            MANIFEST_SYSTEM_BIN_SET["$word"]=1
        done < <(local_app_words "$LOCAL_APPS_FILE" "$sec" system_bins)
        while IFS= read -r word; do
            [[ -n $word ]] || continue
            MANIFEST_SYSTEM_DESKTOPS+=("$word")
            MANIFEST_SYSTEM_DESKTOP_SET["$word"]=1
        done < <(local_app_words "$LOCAL_APPS_FILE" "$sec" system_desktops)
        while IFS= read -r word; do
            [[ -n $word ]] || continue
            MANIFEST_SYSTEM_OPT_DIRS+=("$word")
            MANIFEST_SYSTEM_OPT_DIR_SET["$word"]=1
        done < <(local_app_words "$LOCAL_APPS_FILE" "$sec" system_opt_dirs)
    done < <(local_app_sections "$LOCAL_APPS_FILE")
}

load_declared_source_rpms() {
    DECLARED_SOURCE_RPMS=()
    (( ${#DECLARED_RPMS[@]} )) || return 0
    local name src
    while IFS=$'\t' read -r name src; do
        [[ -n ${name:-} && -n ${src:-} ]] || continue
        DECLARED_SOURCE_RPMS["$src"]=1
    done < <(rpm -q --qf '%{NAME}\t%{SOURCERPM}\n' -- "${DECLARED_RPMS[@]}" 2>/dev/null \
        | awk -F'\t' 'NF == 2 && $1 !~ /^package / { print $1 "\t" $2 }')
}

collect_installed_desktop_rpms() {
    INSTALLED_DESKTOP_RPMS=()
    UNOWNED_SYSTEM_DESKTOPS=()
    PROVIDER_SOURCE=()
    local -a files=()
    local d f line name src path
    local -A seen=()

    for d in "${SYSTEM_DESKTOP_DIRS[@]}"; do
        [[ -d $d ]] || continue
        for f in "$d"/*.desktop; do
            if [[ -e $f || -L $f ]]; then
                files+=("$f")
            fi
        done
    done
    (( ${#files[@]} )) || return 0

    while IFS= read -r line; do
        if [[ $line == "file "*" is not owned by any package" ]]; then
            path=${line#file }
            path=${path% is not owned by any package}
            if [[ -z ${MANIFEST_SYSTEM_DESKTOP_SET[${path##*/}]:-} ]]; then
                UNOWNED_SYSTEM_DESKTOPS+=("$path")
            fi
            continue
        fi
        [[ $line == *$'\t'* ]] || continue
        IFS=$'\t' read -r name src _ <<< "$line"
        [[ -n $name ]] || continue
        if [[ -z ${seen[$name]:-} ]]; then
            seen["$name"]=1
            PROVIDER_SOURCE["$name"]=$src
            INSTALLED_DESKTOP_RPMS+=("$name")
        fi
    done < <(rpm -qf --qf '%{NAME}\t%{SOURCERPM}\t%{VENDOR}\n' -- "${files[@]}" 2>/dev/null || true)
}

classify_desktop_pkg() {
    # classify_desktop_pkg <pkg> [source-rpm] — echoes declared|base|dep|extra
    local pkg=$1 src=${2:-}
    if [[ -n ${DECLARED_RPM_SET[$pkg]:-} ]]; then
        printf 'declared'
        return 0
    fi
    if [[ -n $src && -n ${DECLARED_SOURCE_RPMS[$src]:-} ]]; then
        printf 'declared'
        return 0
    fi
    if [[ -n ${BASE_DESKTOP_RPM_SET[$pkg]:-} ]]; then
        printf 'base'
        return 0
    fi
    if [[ -n ${DEPENDENCY_ONLY_RPM_SET[$pkg]:-} ]]; then
        printf 'dep'
        return 0
    fi
    printf 'extra'
}

classify_desktop_rpms() {
    EXTRA_DESKTOP_RPMS=()
    BASE_DESKTOP_FOUND=()
    DEPENDENCY_ONLY_FOUND=()
    COVERED_DESKTOP_RPMS=()
    local pkg kind
    while IFS= read -r pkg; do
        [[ -n $pkg ]] || continue
        kind=$(classify_desktop_pkg "$pkg" "${PROVIDER_SOURCE[$pkg]:-}")
        case $kind in
            declared) COVERED_DESKTOP_RPMS+=("$pkg") ;;
            base)     BASE_DESKTOP_FOUND+=("$pkg") ;;
            dep)      DEPENDENCY_ONLY_FOUND+=("$pkg") ;;
            extra)    EXTRA_DESKTOP_RPMS+=("$pkg") ;;
        esac
    done < <(printf '%s\n' "${INSTALLED_DESKTOP_RPMS[@]}" | sort -u)
}

collect_user_installed_drift() {
    EXTRA_USER_RPMS=()
    HISTORY_UNAVAILABLE=0
    if ! command -v python3 >/dev/null 2>&1 || [[ ! -r $HISTORY_DB ]]; then
        HISTORY_UNAVAILABLE=1
        return 0
    fi
    local name out
    # Query dnf5 transaction history read-only for packages whose latest
    # action installs/upgrades them and whose reason is User/External User.
    # Exclude packages that are already declared/script-managed, Fedora
    # Workstation desktop defaults, kernels, and initial image-build
    # transactions (kiwi/installroot).
    if ! out=$(python3 - "$HISTORY_DB" \
        "${!DECLARED_RPM_SET[@]}" "${SCRIPT_INSTALLED_RPMS[@]}" "${BASE_DESKTOP_RPMS[@]}" \
        "${DEPENDENCY_ONLY_RPMS[@]}" <<'PY' 2>/dev/null
import sqlite3
import sys

db = sys.argv[1]
excluded = set(sys.argv[2:])
con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
cur = con.cursor()
rows = cur.execute(
    """
    SELECT pn.name, ta.name, COALESCE(tr.name, 'None'), t.id,
           COALESCE(t.description, '')
    FROM trans_item ti
    JOIN rpm r ON r.item_id = ti.item_id
    JOIN pkg_name pn ON pn.id = r.name_id
    JOIN trans t ON t.id = ti.trans_id
    JOIN trans_item_action ta ON ta.id = ti.action_id
    LEFT JOIN trans_item_reason tr ON tr.id = ti.reason_id
    LEFT JOIN trans_state ts ON ts.id = t.state_id
    WHERE ts.name = 'Ok'
    ORDER BY t.id, ti.id
    """
)
latest = {}
for name, action, reason, tid, desc in rows:
    latest[name] = (action, reason, tid, desc)

for name, (action, reason, _tid, desc) in sorted(latest.items()):
    if action not in ("Install", "Upgrade", "Downgrade", "Reinstall"):
        continue
    if reason not in ("User", "External User"):
        continue
    if name in excluded:
        continue
    if name == "kernel" or name.startswith("kernel-"):
        continue
    if "kiwi_dnf5.config" in desc or "--installroot" in desc:
        continue
    print(name)
PY
    ); then
        HISTORY_UNAVAILABLE=1
        return 0
    fi
    while IFS= read -r name; do
        if [[ -n $name ]]; then
            EXTRA_USER_RPMS+=("$name")
        fi
    done <<< "$out"
}

collect_missing_declared() {
    MISSING_CORE=()
    SECTION_MISSING=()
    local sec p
    local -a miss=()

    for p in "${CORE_RPMS[@]}"; do
        [[ -n ${INSTALLED_RPM_SET[$p]:-} ]] || MISSING_CORE+=("$p")
    done

    for sec in "${OPTIONAL_SECTIONS[@]}"; do
        miss=()
        while IFS= read -r p; do
            if [[ -n $p && -z ${INSTALLED_RPM_SET[$p]:-} ]]; then
                miss+=("$p")
            fi
        done < <(section_pkgs "$USER_APPS_FILE" "$sec")
        if (( ${#miss[@]} )); then
            SECTION_MISSING["$sec"]="${miss[*]}"
        fi
    done
    for sec in "${PENTEST_RPM_SECTIONS[@]}"; do
        miss=()
        while IFS= read -r p; do
            if [[ -n $p && -z ${INSTALLED_RPM_SET[$p]:-} ]]; then
                miss+=("$p")
            fi
        done < <(section_pkgs "$PENTEST_FILE" "$sec")
        if (( ${#miss[@]} )); then
            SECTION_MISSING["$sec"]="${miss[*]}"
        fi
    done
    for sec in "${ADDON_SECTIONS[@]}"; do
        miss=()
        while IFS= read -r p; do
            if [[ -n $p && -z ${INSTALLED_RPM_SET[$p]:-} ]]; then
                miss+=("$p")
            fi
        done < <(section_pkgs "$USER_APPS_FILE" "$sec")
        if (( ${#miss[@]} )); then
            SECTION_MISSING["$sec"]="${miss[*]}"
        fi
    done
}

collect_flatpak_drift() {
    UNDECLARED_FLATPAKS=()
    MISSING_FLATPAKS=()
    (( CHECK_FLATPAK )) || return 0
    if ! command -v flatpak >/dev/null 2>&1; then
        FLATPAK_UNAVAILABLE=1
        return 0
    fi
    local id inst origin
    local -A declared=() installed=()
    for id in "${DECLARED_FLATPAKS[@]}"; do
        declared["$id"]=1
    done
    while IFS=$'\t' read -r id inst origin; do
        [[ -n ${id:-} ]] || continue
        installed["$id"]=1
        if [[ -z ${declared[$id]:-} ]]; then
            if [[ -n ${origin:-} ]]; then
                UNDECLARED_FLATPAKS+=("$id ($inst, $origin)")
            else
                UNDECLARED_FLATPAKS+=("$id ($inst)")
            fi
        fi
    done < <(flatpak list --app --columns=application,installation,origin 2>/dev/null || true)
    for id in "${DECLARED_FLATPAKS[@]}"; do
        [[ -n ${installed[$id]:-} ]] || MISSING_FLATPAKS+=("$id")
    done
}

desktop_entry_name() {
    local file=$1 name
    name=$(sed -n 's/^Name=//p' "$file" 2>/dev/null | head -n 1)
    printf '%s' "${name:-${file##*/}}"
}

desktop_entry_exec_bin() {
    local file=$1 exec_line cmd
    exec_line=$(sed -n 's/^Exec=//p' "$file" 2>/dev/null | head -n 1)
    if [[ $exec_line == \"* ]]; then
        cmd=${exec_line#\"}
        cmd=${cmd%%\"*}
    else
        cmd=${exec_line%% *}
    fi
    printf '%s' "${cmd##*/}"
}

desktop_entry_is_hidden() {
    local file=$1
    grep -Eq '^(NoDisplay|Hidden)=true$' "$file" 2>/dev/null
}

desktop_entry_is_distrobox() {
    # Distrobox writes container launchers and exported-app entries; these are
    # managed by scripts/fedora/distrobox.sh rather than manual local installs.
    local file=$1
    grep -Eq '^Categories=([^;]*;)*Distrobox(;|$)' "$file" 2>/dev/null && return 0
    grep -Eq '^TryExec=([^ ]*/)?distrobox$' "$file" 2>/dev/null && return 0
    grep -Eq '^Exec=([^ ]*/)?distrobox[[:space:]]+enter([[:space:]]|$)' "$file" 2>/dev/null && return 0
    return 1
}

build_managed_local_bins() {
    # Fills the caller's MANAGED_BIN_SET associative array (name passed as $1).
    local -n set_ref=$1
    local b line name
    set_ref=()
    for b in "${MANAGED_LOCAL_BINS[@]}" "${MANIFEST_LOCAL_BINS[@]}"; do
        set_ref["$b"]=1
    done
    while IFS= read -r line; do
        [[ -n $line ]] || continue
        read -r _ name _ <<< "$line"
        if [[ -n ${name:-} ]]; then
            # shellcheck disable=SC2034  # nameref assigned for the caller
            set_ref["$name"]=1
        fi
    done < <(section_pkgs "$PENTEST_FILE" external)
}

collect_missing_external_tools() {
    MISSING_EXTERNAL_TOOLS=()
    (( CHECK_LOCAL )) || return 0
    local tool
    for tool in "${DECLARED_EXTERNAL_TOOLS[@]}"; do
        if [[ ! -x "$AUDIT_HOME/.local/bin/$tool" ]]; then
            MISSING_EXTERNAL_TOOLS+=("$tool")
        fi
    done
}

collect_local_drift() {
    UNMANAGED_DESKTOP_ENTRIES=()
    UNMANAGED_BINS=()
    UNMANAGED_SYSTEM_BINS=()
    UNMANAGED_APPIMAGES=()
    UNMANAGED_APP_DIRS=()
    (( CHECK_LOCAL )) || return 0

    local home=$AUDIT_HOME
    local -A managed_bins=()
    build_managed_local_bins managed_bins

    local dir f base name bin pattern managed

    # User desktop entries (~/.local/share/applications)
    dir="$home/.local/share/applications"
    if [[ -d $dir ]]; then
        for f in "$dir"/*.desktop; do
            [[ -e $f || -L $f ]] || continue
            base=${f##*/}
            if [[ $base == wine-extension-* ]]; then
                continue
            fi
            if desktop_entry_is_hidden "$f"; then
                continue
            fi
            if desktop_entry_is_distrobox "$f"; then
                continue
            fi
            managed=0
            if [[ -n ${MANIFEST_LOCAL_DESKTOP_SET[$base]:-} ]]; then
                managed=1
            fi
            for pattern in "${MANAGED_LOCAL_DESKTOPS[@]}"; do
                # shellcheck disable=SC2053  # intentional glob match
                if [[ $base == $pattern ]]; then
                    managed=1
                    break
                fi
            done
            if (( managed )); then
                continue
            fi
            bin=$(desktop_entry_exec_bin "$f")
            if [[ -n $bin && -n ${managed_bins[$bin]:-} ]]; then
                continue
            fi
            name=$(desktop_entry_name "$f")
            UNMANAGED_DESKTOP_ENTRIES+=("$name ($base)")
        done
    fi

    # User CLI tools (~/.local/bin)
    dir="$home/.local/bin"
    if [[ -d $dir ]]; then
        for f in "$dir"/*; do
            [[ -e $f || -L $f ]] || continue
            if [[ -d $f ]]; then
                continue
            fi
            base=${f##*/}
            if [[ -n ${managed_bins[$base]:-} || -n ${MANIFEST_LOCAL_BIN_SET[$base]:-} ]]; then
                continue
            fi
            UNMANAGED_BINS+=("$base")
        done
    fi

    # System CLI tools (/usr/local/bin)
    if [[ -n $SYSTEM_BIN_DIR && -d $SYSTEM_BIN_DIR ]]; then
        for f in "$SYSTEM_BIN_DIR"/*; do
            [[ -e $f || -L $f ]] || continue
            if [[ -d $f ]]; then
                continue
            fi
            base=${f##*/}
            if [[ -n ${MANIFEST_SYSTEM_BIN_SET[$base]:-} ]]; then
                continue
            fi
            managed=0
            if [[ -n ${managed_bins[$base]:-} ]]; then
                managed=1
            elif command -v rpm >/dev/null 2>&1; then
                if rpm -qf "$f" >/dev/null 2>&1; then
                    managed=1
                fi
            fi
            (( managed )) && continue
            UNMANAGED_SYSTEM_BINS+=("$base")
        done
    fi

    # User app directories (~/.local/opt)
    dir="$home/.local/opt"
    if [[ -d $dir ]]; then
        for f in "$dir"/*; do
            [[ -d $f || -L $f ]] || continue
            base=${f##*/}
            if [[ -n ${MANIFEST_LOCAL_APP_DIR_SET[$base]:-} ]]; then
                continue
            fi
            managed=0
            for pattern in "${MANAGED_LOCAL_APP_DIRS[@]}"; do
                if [[ $base == "$pattern" ]]; then
                    managed=1
                    break
                fi
            done
            (( managed )) && continue
            UNMANAGED_APP_DIRS+=("$f")
        done
    fi

    # User AppImages / app bundles (~/Applications)
    dir="$home/Applications"
    if [[ -d $dir ]]; then
        for f in "$dir"/*; do
            [[ -f $f || -L $f ]] || continue
            base=${f##*/}
            if [[ -n ${MANIFEST_LOCAL_APPIMAGE_SET[$base]:-} ]]; then
                continue
            fi
            UNMANAGED_APPIMAGES+=("$f")
        done
    fi

    # System-wide app dirs not owned by any RPM (e.g. /opt/antigravity-ide)
    if [[ -n $OPT_DIR && -d $OPT_DIR ]] && command -v rpm >/dev/null 2>&1; then
        for f in "$OPT_DIR"/*; do
            [[ -e $f || -L $f ]] || continue
            base=${f##*/}
            if [[ -n ${MANIFEST_SYSTEM_OPT_DIR_SET[$base]:-} ]]; then
                continue
            fi
            if ! rpm -qf "$f" >/dev/null 2>&1; then
                UNMANAGED_APP_DIRS+=("$f")
            fi
        done
    fi
}

drift_count() {
    local n=0
    n=$((n + ${#EXTRA_DESKTOP_RPMS[@]}))
    n=$((n + ${#EXTRA_USER_RPMS[@]}))
    n=$((n + ${#UNDECLARED_FLATPAKS[@]}))
    n=$((n + ${#MISSING_FLATPAKS[@]}))
    n=$((n + ${#UNMANAGED_DESKTOP_ENTRIES[@]}))
    n=$((n + ${#UNMANAGED_BINS[@]}))
    n=$((n + ${#UNMANAGED_SYSTEM_BINS[@]}))
    n=$((n + ${#UNMANAGED_APPIMAGES[@]}))
    n=$((n + ${#UNMANAGED_APP_DIRS[@]}))
    n=$((n + ${#UNOWNED_SYSTEM_DESKTOPS[@]}))
    n=$((n + ${#MISSING_CORE[@]}))
    n=$((n + ${#MISSING_EXTERNAL_TOOLS[@]}))
    printf '%s' "$n"
}

print_list() {
    local item
    for item in "$@"; do
        printf '  - %s\n' "$item"
    done
}

report_audit() {
    local sec items total_drift

    step "Installed desktop RPM apps not declared in manifests"
    if (( ${#EXTRA_DESKTOP_RPMS[@]} == 0 )); then
        ok "None — every installed desktop RPM app is declared or a Fedora Workstation default."
    else
        warn "${#EXTRA_DESKTOP_RPMS[@]} installed desktop RPM app(s) not covered by manifests/scripts:"
        print_list "${EXTRA_DESKTOP_RPMS[@]}"
    fi

    step "User-installed RPM packages not declared in manifests/scripts"
    if (( HISTORY_UNAVAILABLE )); then
        info "dnf5 transaction history not readable — skipped."
    elif (( ${#EXTRA_USER_RPMS[@]} == 0 )); then
        ok "None — user-installed RPMs match manifests/scripts."
    else
        warn "${#EXTRA_USER_RPMS[@]} user-installed RPM package(s) not covered by manifests/scripts:"
        print_list "${EXTRA_USER_RPMS[@]}"
    fi

    step "Installed Flatpak apps not declared in [flatpak]"
    if (( ! CHECK_FLATPAK )); then
        info "Skipped (--no-flatpak)."
    elif (( FLATPAK_UNAVAILABLE )); then
        warn "flatpak command not available — skipped."
    elif (( ${#UNDECLARED_FLATPAKS[@]} == 0 )); then
        ok "None — every installed Flatpak app is declared in [flatpak]."
    else
        warn "${#UNDECLARED_FLATPAKS[@]} installed Flatpak app(s) not in manifests/fedora-user-apps.ini [flatpak]:"
        print_list "${UNDECLARED_FLATPAKS[@]}"
    fi

    step "Unmanaged local apps and tools (not installed by setup scripts)"
    if (( ! CHECK_LOCAL )); then
        info "Skipped (--no-local)."
    else
        local found_local=0
        if (( ${#UNMANAGED_DESKTOP_ENTRIES[@]} )); then
            found_local=1
            warn "User desktop entries (~/.local/share/applications):"
            print_list "${UNMANAGED_DESKTOP_ENTRIES[@]}"
        fi
        if (( ${#UNOWNED_SYSTEM_DESKTOPS[@]} )); then
            found_local=1
            warn "System desktop entries not owned by any RPM:"
            print_list "${UNOWNED_SYSTEM_DESKTOPS[@]}"
        fi
        if (( ${#UNMANAGED_APP_DIRS[@]} )); then
            found_local=1
            warn "App directories not managed/owned by RPMs:"
            print_list "${UNMANAGED_APP_DIRS[@]}"
        fi
        if (( ${#UNMANAGED_APPIMAGES[@]} )); then
            found_local=1
            warn "Files in ~/Applications:"
            print_list "${UNMANAGED_APPIMAGES[@]}"
        fi
        if (( ${#UNMANAGED_BINS[@]} )); then
            found_local=1
            warn "Unmanaged ~/.local/bin tools:"
            print_list "${UNMANAGED_BINS[@]}"
        fi
        if (( ${#UNMANAGED_SYSTEM_BINS[@]} )); then
            found_local=1
            warn "Unmanaged /usr/local/bin tools:"
            print_list "${UNMANAGED_SYSTEM_BINS[@]}"
        fi
        if (( ! found_local )); then
            ok "None — user-local apps match script-managed tools."
        fi
    fi

    step "Declared pentest [external] tools missing from ~/.local/bin"
    if (( ! CHECK_LOCAL )); then
        info "Skipped (--no-local)."
    elif (( ${#MISSING_EXTERNAL_TOOLS[@]} == 0 )); then
        ok "All declared [external] tools are present in ~/.local/bin."
    else
        warn "${#MISSING_EXTERNAL_TOOLS[@]} declared [external] tool(s) missing from ~/.local/bin:"
        print_list "${MISSING_EXTERNAL_TOOLS[@]}"
    fi

    step "Declared core packages missing from this machine"
    if (( ${#MISSING_CORE[@]} == 0 )); then
        ok "All core manifest packages are installed."
    else
        err "${#MISSING_CORE[@]} core manifest package(s) missing:"
        print_list "${MISSING_CORE[@]}"
    fi

    step "Optional / add-on sections not installed (informational)"
    local any_missing=0
    for sec in "${OPTIONAL_SECTIONS[@]}" "${PENTEST_RPM_SECTIONS[@]}" "${ADDON_SECTIONS[@]}"; do
        [[ -n ${SECTION_MISSING[$sec]:-} ]] || continue
        any_missing=1
        read -r -a items <<< "${SECTION_MISSING[$sec]}"
        printf '  %s: %d not installed\n' "$sec" "${#items[@]}"
        if (( VERBOSE )); then
            printf '    %s\n' "${items[*]}"
        fi
    done
    if (( any_missing )); then
        (( VERBOSE )) || info "Use --verbose to list missing optional/add-on package names."
    else
        ok "All optional/add-on sections are installed."
    fi
    if (( CHECK_FLATPAK && ! FLATPAK_UNAVAILABLE && ${#MISSING_FLATPAKS[@]} > 0 )); then
        warn "Declared Flatpak apps not installed (${#MISSING_FLATPAKS[@]}):"
        print_list "${MISSING_FLATPAKS[@]}"
    fi

    step "Coverage notes"
    printf '  Desktop RPM providers checked: %d (declared/covered: %d, Workstation base: %d, dependency-only: %d, undeclared: %d)\n' \
        "${#INSTALLED_DESKTOP_RPMS[@]}" "${#COVERED_DESKTOP_RPMS[@]}" "${#BASE_DESKTOP_FOUND[@]}" \
        "${#DEPENDENCY_ONLY_FOUND[@]}" "${#EXTRA_DESKTOP_RPMS[@]}"
    if (( VERBOSE )); then
        printf '  Workstation base (ignored):\n'
        printf '    %s\n' "${BASE_DESKTOP_FOUND[*]}"
        if (( ${#DEPENDENCY_ONLY_FOUND[@]} )); then
            printf '  Dependency-only (ignored): %s\n' "${DEPENDENCY_ONLY_FOUND[*]}"
        fi
    fi
    printf '  Script-managed RPMs outside manifests: %s\n' "${SCRIPT_INSTALLED_RPMS[*]}"
    printf '  Managed user-local bins: %s\n' "${MANAGED_LOCAL_BINS[*]} ${DECLARED_EXTERNAL_TOOLS[*]:-} ${MANIFEST_LOCAL_BINS[*]:-}"
    if (( LOCAL_APPS_LOADED )); then
        printf '  Manifest-managed local apps: bins=%s desktops=%s app_dirs=%s appimages=%s\n' \
            "${#MANIFEST_LOCAL_BINS[@]}" "${#MANIFEST_LOCAL_DESKTOPS[@]}" \
            "${#MANIFEST_LOCAL_APP_DIRS[@]}" "${#MANIFEST_LOCAL_APPIMAGES[@]}"
        printf '  Manifest-managed system entries: bins=%s desktops=%s opt_dirs=%s\n' \
            "${#MANIFEST_SYSTEM_BINS[@]}" "${#MANIFEST_SYSTEM_DESKTOPS[@]}" \
            "${#MANIFEST_SYSTEM_OPT_DIRS[@]}"
    fi

    total_drift=$(drift_count)
    banner "Audit summary"
    if (( total_drift == 0 )); then
        ok "No drift: installed apps match the setup manifests and scripts."
    else
        warn "Drift detected: ${total_drift} item(s) outside manifests/scripts (see sections above)."
    fi
}

main() {
    while (($#)); do
        case $1 in
            --strict)     STRICT=1 ;;
            --no-flatpak) CHECK_FLATPAK=0 ;;
            --no-local)   CHECK_LOCAL=0 ;;
            --verbose|-v) VERBOSE=1 ;;
            -h|--help)    usage; exit 0 ;;
            *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
        esac
        shift
    done

    [[ -f $USER_APPS_FILE ]] || die "Manifest not found: $USER_APPS_FILE"
    [[ -f $PENTEST_FILE ]] || die "Manifest not found: $PENTEST_FILE"
    [[ -f $LOCAL_APPS_FILE ]] || die "Manifest not found: $LOCAL_APPS_FILE"
    command -v rpm >/dev/null 2>&1 || die "rpm command not found (this audit targets Fedora)."

    banner "User apps audit — installed vs setup manifests (read-only)"
    init_static_sets
    collect_installed_rpms
    collect_declared
    load_local_manifest_ownership
    load_declared_source_rpms
    collect_installed_desktop_rpms
    classify_desktop_rpms
    collect_user_installed_drift
    collect_missing_declared
    collect_flatpak_drift
    collect_local_drift
    collect_missing_external_tools
    report_audit

    if (( STRICT )) && (( $(drift_count) > 0 )); then
        return 1
    fi
    return 0
}
