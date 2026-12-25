#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/local-apps-install.sh — implementation for Stage 14
#  (scripts/fedora/14-local-apps.sh). Sourced by the thin CLI wrapper.
# =============================================================================

usage() {
    cat <<EOF
Usage: sudo $0 [--dry-run]

Installs the pinned local/third-party apps declared in
manifests/fedora-local-apps.ini. System files under /opt, /usr/local/bin,
/usr/share/applications and /usr/share/icons are written as root; user files
are installed as the target user.

  --dry-run   Show what would be done without changing the system.
  -h, --help  Show this help.
EOF
}

parse_args() {
    DRY_RUN=0
    while (($#)); do
        case $1 in
            --dry-run) DRY_RUN=1 ;;
            -h|--help) usage; exit 0 ;;
            *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
        esac
        shift
    done
}

LOCAL_APPS_FILE="$ROOT_DIR/manifests/fedora-local-apps.ini"
CACHE_DIR=""

local_get() {
    local_app_get "$LOCAL_APPS_FILE" "$1" "$2"
}

need_val() {
    local val
    val=$(local_get "$1" "$2")
    [[ -n $val ]] || die "Missing '$2' in [$1] of $LOCAL_APPS_FILE"
    printf '%s\n' "$val"
}

need_first_word() {
    local val
    val=$(local_app_first_word "$LOCAL_APPS_FILE" "$1" "$2")
    [[ -n $val ]] || die "Missing '$2' in [$1] of $LOCAL_APPS_FILE"
    printf '%s\n' "$val"
}

local_apps_shell_quote() {
    local value=$1
    printf "'%s'" "${value//\'/\'\\\'\'}"
}

local_apps_json_quote() {
    local value=$1
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    value=${value//$'\b'/\\b}
    value=${value//$'\f'/\\f}
    value=${value//$'\n'/\\n}
    value=${value//$'\r'/\\r}
    value=${value//$'\t'/\\t}
    printf '"%s"' "$value"
}

fetch_verified() {
    # fetch_verified <url> <sha256> <dest> <label>
    local url=$1 sha=$2 dest=$3 label=$4
    ensure_owned_dir "$CACHE_DIR"
    ensure_downloaded_verified "$url" "$sha" "$dest" "$label" \
        --retry 5 --retry-all-errors --retry-delay 2
}

install_user_content() {
    # install_user_content <dest> <mode> [label] < content
    local dest=$1 mode=${2:-0644} label=${3:-$1}
    if (( DRY_RUN )); then
        cat >/dev/null
        info "[dry-run] would write $label"
        _log_write "DRYRUN write $dest"
        return 0
    fi
    ensure_owned_dir "$(dirname "$dest")"
    local tmp
    tmp=$(mktemp) || die "mktemp failed for $label"
    if ! cat > "$tmp"; then
        rm -f "$tmp"
        die "Failed to read content for $label"
    fi
    if [[ -f $dest && ! -L $dest ]] && cmp -s "$tmp" "$dest"; then
        rm -f "$tmp"
        info "$label already up to date."
        return 0
    fi
    install_user_from_stdin "$dest" "$mode" < "$tmp"
    rm -f "$tmp"
    ok "Installed: $label"
}

install_user_content_string() {
    # install_user_content_string <dest> <mode> <content> [label]
    local dest=$1 mode=$2 content=$3 label=${4:-$1}
    install_user_content "$dest" "$mode" "$label" <<< "$content"
}

install_root_content() {
    # install_root_content <dest> <mode> [label] < content
    local dest=$1 mode=${2:-0644} label=${3:-$1}
    if (( DRY_RUN )); then
        cat >/dev/null
        info "[dry-run] would write $label"
        _log_write "DRYRUN write $dest"
        return 0
    fi
    local tmp
    tmp=$(mktemp) || die "mktemp failed for $label"
    if ! cat > "$tmp"; then
        rm -f "$tmp"
        die "Failed to read content for $label"
    fi
    if [[ -f $dest && ! -L $dest ]] && cmp -s "$tmp" "$dest"; then
        rm -f "$tmp"
        info "$label already up to date."
        return 0
    fi
    _atomic_write_file "$dest" "$mode" < "$tmp"
    rm -f "$tmp"
    ok "Installed: $label"
}

ensure_user_symlink() {
    # ensure_user_symlink <link> <target> [label]
    local link=$1 target=$2 label=${3:-$1}
    if (( DRY_RUN )); then
        info "[dry-run] would link $label -> $target"
        return 0
    fi
    ensure_owned_dir "$(dirname "$link")"
    if [[ -L $link ]]; then
        if [[ $(readlink "$link" 2>/dev/null || true) == "$target" ]]; then
            info "$label already up to date."
            return 0
        fi
        run_as_user ln -sfn "$target" "$link"
        ok "Updated symlink: $label -> $target"
    elif [[ -e $link ]]; then
        die "Refusing to replace non-symlink path with symlink: $link"
    else
        run_as_user ln -s "$target" "$link"
        ok "Created symlink: $label -> $target"
    fi
}

ensure_root_symlink() {
    # ensure_root_symlink <link> <target> [label]
    local link=$1 target=$2 label=${3:-$1}
    if (( DRY_RUN )); then
        info "[dry-run] would link $label -> $target"
        return 0
    fi
    mkdir -p "$(dirname "$link")"
    if [[ -L $link ]]; then
        if [[ $(readlink "$link" 2>/dev/null || true) == "$target" ]]; then
            info "$label already up to date."
            return 0
        fi
        ln -sfn "$target" "$link"
        ok "Updated symlink: $label -> $target"
    elif [[ -e $link ]]; then
        die "Refusing to replace non-symlink path with symlink: $link"
    else
        ln -s "$target" "$link"
        ok "Created symlink: $label -> $target"
    fi
}

extract_asar_entry() {
    # extract_asar_entry <app.asar> <entry/path> <output>
    local asar=$1 entry=$2 out=$3
    python3 - "$asar" "$entry" "$out" <<'PY'
import json
import struct
import sys

asar, entry, out = sys.argv[1:4]
with open(asar, "rb") as fh:
    prefix = fh.read(16)
    if len(prefix) != 16:
        raise SystemExit("invalid asar header")
    _a, header_size, _c, json_size = struct.unpack("<IIII", prefix)
    header = json.loads(fh.read(json_size))
    node = header
    for part in entry.split("/"):
        node = node["files"][part]
    offset = int(node["offset"])
    size = int(node["size"])
    fh.seek(8 + header_size + offset)
    data = fh.read(size)
    if len(data) != size:
        raise SystemExit("truncated asar entry")
with open(out, "wb") as fh:
    fh.write(data)
PY
}

# -----------------------------------------------------------------------------
#  Antigravity IDE (system-wide)
# -----------------------------------------------------------------------------
antigravity_ide_desktop_body() {
    local install_dir=${1:-/opt/antigravity-ide}
    cat <<EOF
[Desktop Entry]
Name=Antigravity IDE
Comment=Google Antigravity agentic IDE
Exec=$install_dir/antigravity-ide %F
Icon=antigravity-ide
Terminal=false
Type=Application
Categories=Development;IDE;
StartupNotify=true
StartupWMClass=Antigravity
MimeType=text/plain;inode/directory;
EOF
}

antigravity_ide_installed() {
    local install_dir=$1 binary_sha=$2 icon_name=$3 icon_sha=$4 desktop_name=$5 system_bin=$6
    local icon_path="/usr/share/icons/hicolor/scalable/apps/$icon_name"
    local desktop_path="/usr/share/applications/$desktop_name"
    [[ -d $install_dir && ! -L $install_dir ]] || return 1
    [[ -x $install_dir/antigravity-ide && ! -L $install_dir/antigravity-ide ]] || return 1
    sha256_matches "$install_dir/antigravity-ide" "$binary_sha" || return 1
    [[ -x $install_dir/bin/antigravity-ide ]] || return 1
    [[ -f $install_dir/chrome-sandbox && ! -L $install_dir/chrome-sandbox ]] || return 1
    [[ $(stat -c '%a %u:%g' "$install_dir/chrome-sandbox" 2>/dev/null || true) == "4755 0:0" ]] || return 1
    [[ -f $icon_path && ! -L $icon_path ]] || return 1
    sha256_matches "$icon_path" "$icon_sha" || return 1
    [[ -f $desktop_path && ! -L $desktop_path ]] || return 1
    cmp -s "$desktop_path" <(antigravity_ide_desktop_body "$install_dir") || return 1
    [[ -L /usr/local/bin/$system_bin \
        && $(readlink "/usr/local/bin/$system_bin" 2>/dev/null || true) == "$install_dir/bin/antigravity-ide" ]] || return 1
}

install_antigravity_ide() {
    local version url sha archive_root install_dir binary_sha desktop icon_source icon_name icon_sha
    local system_opt_dir system_bin
    local archive stage icon_src
    version=$(need_val antigravity-ide version)
    url=$(need_val antigravity-ide url)
    sha=$(need_val antigravity-ide sha256)
    archive_root=$(need_val antigravity-ide archive_root)
    binary_sha=$(need_val antigravity-ide binary_sha256)
    system_opt_dir=$(need_first_word antigravity-ide system_opt_dirs)
    system_bin=$(need_first_word antigravity-ide system_bins)
    desktop=$(need_first_word antigravity-ide system_desktops)
    install_dir="/opt/$system_opt_dir"
    icon_source=$(need_val antigravity-ide icon_source)
    icon_name=$(need_val antigravity-ide icon_name)
    icon_sha=$(need_val antigravity-ide icon_sha256)

    if antigravity_ide_installed "$install_dir" "$binary_sha" "$icon_name" "$icon_sha" "$desktop" "$system_bin"; then
        info "Antigravity IDE ${version} already installed: $install_dir"
        return 0
    fi
    if (( DRY_RUN )); then
        info "[dry-run] would install Antigravity IDE ${version} to $install_dir, icon and desktop entry"
        return 0
    fi

    archive="$CACHE_DIR/antigravity-ide.tar.gz"
    fetch_verified "$url" "$sha" "$archive" "Antigravity IDE ${version}"
    assert_safe_archive "$archive" tar

    stage="$CACHE_DIR/antigravity-ide.extract"
    run_as_user rm -rf -- "$stage"
    ensure_owned_dir "$stage"
    run_as_user tar xzf "$archive" -C "$stage"
    [[ -d $stage/$archive_root ]] || die "Antigravity IDE archive root missing: $archive_root"
    sha256_matches "$stage/$archive_root/antigravity-ide" "$binary_sha" \
        || die "Antigravity IDE binary sha256 mismatch after extraction"
    [[ -f $stage/$archive_root/$icon_source ]] \
        || die "Antigravity IDE icon source missing: $icon_source"
    sha256_matches "$stage/$archive_root/$icon_source" "$icon_sha" \
        || die "Antigravity IDE icon sha256 mismatch after extraction"

    [[ ! -L $install_dir ]] || die "Refusing symlinked install dir: $install_dir"
    [[ ! -e $install_dir || -d $install_dir ]] || die "Install path is not a directory: $install_dir"
    mkdir -p /opt
    rm -rf -- "$install_dir"
    mv "$stage/$archive_root" "$install_dir"
    chown -R root:root "$install_dir"
    chmod 4755 "$install_dir/chrome-sandbox"
    run_as_user rm -rf -- "$stage"

    icon_src="$install_dir/$icon_source"
    install_root_content "/usr/share/icons/hicolor/scalable/apps/$icon_name" 0644 \
        "Antigravity IDE icon" < "$icon_src"
    ensure_root_symlink "/usr/local/bin/$system_bin" "$install_dir/bin/antigravity-ide" \
        "Antigravity IDE launcher"
    install_root_content "/usr/share/applications/$desktop" 0644 \
        "Antigravity IDE desktop entry" < <(antigravity_ide_desktop_body "$install_dir")
    ok "Installed Antigravity IDE ${version} to $install_dir"
}

# -----------------------------------------------------------------------------
#  Antigravity App (user-local)
# -----------------------------------------------------------------------------
antigravity_app_desktop_body() {
    local app_dir=$1 binary_name=$2
    cat <<EOF
[Desktop Entry]
Name=Antigravity App
Comment=Google Antigravity App
Exec=$app_dir/$binary_name %F
Icon=antigravity-app
Terminal=false
Type=Application
Categories=Development;IDE;
StartupNotify=true
StartupWMClass=$binary_name
MimeType=text/plain;inode/directory;
EOF
}

antigravity_app_installed() {
    local app_dir=$1 binary_name=$2 binary_sha=$3 asar_sha=$4 icon_name=$5 icon_sha=$6 desktop=$7 bins=$8
    local icon_path="$TARGET_HOME/.local/share/icons/hicolor/512x512/apps/$icon_name"
    local desktop_path="$TARGET_HOME/.local/share/applications/$desktop"
    local bin
    local -a bin_list=()
    [[ -d $app_dir && ! -L $app_dir ]] || return 1
    [[ -x $app_dir/$binary_name && ! -L $app_dir/$binary_name ]] || return 1
    sha256_matches "$app_dir/$binary_name" "$binary_sha" || return 1
    [[ -f $app_dir/resources/app.asar && ! -L $app_dir/resources/app.asar ]] || return 1
    sha256_matches "$app_dir/resources/app.asar" "$asar_sha" || return 1
    [[ -f $icon_path && ! -L $icon_path ]] || return 1
    sha256_matches "$icon_path" "$icon_sha" || return 1
    [[ -f $desktop_path && ! -L $desktop_path ]] || return 1
    cmp -s "$desktop_path" <(antigravity_app_desktop_body "$app_dir" "$binary_name") || return 1
    IFS=$' \t,' read -r -a bin_list <<< "$bins"
    for bin in "${bin_list[@]}"; do
        [[ -L $TARGET_HOME/.local/bin/$bin \
            && $(readlink "$TARGET_HOME/.local/bin/$bin" 2>/dev/null || true) == "$app_dir/$binary_name" ]] || return 1
    done
}

install_antigravity_app() {
    local version url sha archive_root app_dir_name binary_name binary_sha asar_sha
    local icon_entry icon_name icon_sha desktop bins
    local -a app_bins=()
    local app_dir archive stage app_root desktop_path icon_tmp icon_dest
    version=$(need_val antigravity-app version)
    url=$(need_val antigravity-app url)
    sha=$(need_val antigravity-app sha256)
    archive_root=$(need_val antigravity-app archive_root)
    binary_name=$(need_val antigravity-app binary_name)
    binary_sha=$(need_val antigravity-app binary_sha256)
    asar_sha=$(need_val antigravity-app asar_sha256)
    icon_entry=$(need_val antigravity-app icon_entry)
    icon_name=$(need_val antigravity-app icon_name)
    icon_sha=$(need_val antigravity-app icon_sha256)
    desktop=$(need_first_word antigravity-app desktops)
    bins=$(need_val antigravity-app bins)
    app_dir_name=$(need_first_word antigravity-app app_dirs)

    app_dir="$TARGET_HOME/.local/opt/$app_dir_name"
    if antigravity_app_installed "$app_dir" "$binary_name" "$binary_sha" "$asar_sha" "$icon_name" "$icon_sha" "$desktop" "$bins"; then
        info "Antigravity App ${version} already installed: $app_dir"
        return 0
    fi
    if (( DRY_RUN )); then
        info "[dry-run] would install Antigravity App ${version} to $app_dir, launcher, desktop entry and icon"
        return 0
    fi

    archive="$CACHE_DIR/antigravity-app.tar.gz"
    fetch_verified "$url" "$sha" "$archive" "Antigravity App ${version}"
    assert_safe_archive "$archive" tar

    stage="$CACHE_DIR/antigravity-app.extract"
    run_as_user rm -rf -- "$stage"
    ensure_owned_dir "$stage"
    run_as_user tar xzf "$archive" -C "$stage"
    app_root="$stage/$archive_root"
    [[ -d $app_root ]] || die "Antigravity App archive root missing: $archive_root"
    sha256_matches "$app_root/$binary_name" "$binary_sha" \
        || die "Antigravity App binary sha256 mismatch after extraction"
    sha256_matches "$app_root/resources/app.asar" "$asar_sha" \
        || die "Antigravity App app.asar sha256 mismatch after extraction"
    if [[ -e $app_root/chrome-sandbox ]]; then
        run_as_user chmod 0755 "$app_root/chrome-sandbox"
    fi

    ensure_owned_dir "$TARGET_HOME/.local/opt" "$TARGET_HOME/.local/bin" \
        "$TARGET_HOME/.local/share/applications" \
        "$TARGET_HOME/.local/share/icons/hicolor/512x512/apps"
    [[ ! -L $app_dir ]] || die "Refusing symlinked app dir: $app_dir"
    [[ ! -e $app_dir || -d $app_dir ]] || die "App path is not a directory: $app_dir"
    run_as_user rm -rf -- "$app_dir"
    run_as_user mv "$app_root" "$app_dir"
    run_as_user rm -rf -- "$stage"

    icon_tmp=$(mktemp) || die "mktemp failed for Antigravity App icon"
    extract_asar_entry "$app_dir/resources/app.asar" "$icon_entry" "$icon_tmp"
    sha256_matches "$icon_tmp" "$icon_sha" || die "Extracted Antigravity App icon sha256 mismatch"
    icon_dest="$TARGET_HOME/.local/share/icons/hicolor/512x512/apps/$icon_name"
    [[ -L $icon_dest ]] && die "Refusing symlinked icon destination: $icon_dest"
    install_user_from_stdin "$icon_dest" 0644 < "$icon_tmp"
    rm -f "$icon_tmp"
    ok "Installed Antigravity App icon: $icon_dest"

    # Remove the stale 256x256 icon from older releases if present.
    local stale_icon="$TARGET_HOME/.local/share/icons/hicolor/256x256/apps/$icon_name"
    if [[ -f $stale_icon && ! -L $stale_icon ]] && ! sha256_matches "$stale_icon" "$icon_sha"; then
        run_as_user rm -f -- "$stale_icon"
    fi

    local bin_name
    IFS=$' \t,' read -r -a app_bins <<< "$bins"
    for bin_name in "${app_bins[@]}"; do
        ensure_user_symlink "$TARGET_HOME/.local/bin/$bin_name" "$app_dir/$binary_name" \
            "Antigravity App launcher"
    done
    install_user_content "$TARGET_HOME/.local/share/applications/$desktop" 0644 \
        "Antigravity App desktop entry" < <(antigravity_app_desktop_body "$app_dir" "$binary_name")
    ok "Installed Antigravity App ${version} to $app_dir"
}

# -----------------------------------------------------------------------------
#  Antigravity CLI (agy)
# -----------------------------------------------------------------------------
install_agy() {
    local version url sha archive_entry binary_sha bins
    local name archive dest stage src
    version=$(need_val agy version)
    url=$(need_val agy url)
    sha=$(need_val agy sha256)
    archive_entry=$(need_val agy archive_entry)
    binary_sha=$(need_val agy binary_sha256)
    bins=$(need_val agy bins)
    name=$(printf '%s\n' "$bins" | awk '{print $1}')
    dest="$TARGET_HOME/.local/bin/$name"

    if [[ -f $dest && ! -L $dest ]] && sha256_matches "$dest" "$binary_sha" && [[ -x $dest ]]; then
        info "Antigravity CLI ${version} already installed: $dest"
        return 0
    fi
    if (( DRY_RUN )); then
        info "[dry-run] would install Antigravity CLI ${version} to $dest"
        return 0
    fi

    archive="$CACHE_DIR/agy.tar.gz"
    fetch_verified "$url" "$sha" "$archive" "Antigravity CLI ${version}"
    assert_safe_archive "$archive" tar
    stage="$CACHE_DIR/agy.extract"
    run_as_user rm -rf -- "$stage"
    ensure_owned_dir "$stage"
    run_as_user tar xzf "$archive" -C "$stage"
    src="$stage/$archive_entry"
    [[ -f $src && ! -L $src ]] || die "Antigravity CLI binary missing in archive: $archive_entry"
    sha256_matches "$src" "$binary_sha" || die "Antigravity CLI binary sha256 mismatch"
    ensure_owned_dir "$TARGET_HOME/.local/bin"
    [[ ! -L $dest ]] || die "Refusing symlinked destination: $dest"
    [[ ! -d $dest ]] || die "Destination is a directory: $dest"
    run_as_user install -m 0755 "$src" "$dest"
    run_as_user rm -rf -- "$stage"
    ok "Installed Antigravity CLI ${version} to $dest"
}

# -----------------------------------------------------------------------------
#  GNOME GTK4 Theme Switcher
# -----------------------------------------------------------------------------
install_gnome_gtk4_theme_switcher() {
    local version script_url script_sha desktop_url desktop_sha bins desktops
    local script_name desktop_name script_dest desktop_dest script_cache desktop_cache
    version=$(need_val gnome-gtk4-theme-switcher version)
    script_url=$(need_val gnome-gtk4-theme-switcher script_url)
    script_sha=$(need_val gnome-gtk4-theme-switcher script_sha256)
    desktop_url=$(need_val gnome-gtk4-theme-switcher desktop_url)
    desktop_sha=$(need_val gnome-gtk4-theme-switcher desktop_sha256)
    bins=$(need_val gnome-gtk4-theme-switcher bins)
    desktops=$(need_val gnome-gtk4-theme-switcher desktops)
    script_name=$(printf '%s\n' "$bins" | awk '{print $1}')
    desktop_name=$(printf '%s\n' "$desktops" | awk '{print $1}')
    script_dest="$TARGET_HOME/.local/bin/$script_name"
    desktop_dest="$TARGET_HOME/.local/share/applications/$desktop_name"
    script_cache="$CACHE_DIR/gnome-theme-switcher"
    desktop_cache="$CACHE_DIR/org.gnome.GTK4ThemeSwitcher.desktop"

    if [[ -f $script_dest && ! -L $script_dest ]] && sha256_matches "$script_dest" "$script_sha" \
        && [[ -x $script_dest ]] && [[ -f $desktop_dest && ! -L $desktop_dest ]] \
        && sha256_matches "$desktop_dest" "$desktop_sha"; then
        info "GNOME GTK4 Theme Switcher ${version} already installed."
        return 0
    fi
    if (( DRY_RUN )); then
        info "[dry-run] would install GNOME GTK4 Theme Switcher ${version} to $script_dest and $desktop_dest"
        return 0
    fi

    fetch_verified "$script_url" "$script_sha" "$script_cache" "GNOME GTK4 Theme Switcher script"
    fetch_verified "$desktop_url" "$desktop_sha" "$desktop_cache" "GNOME GTK4 Theme Switcher desktop"
    install_user_from_stdin "$script_dest" 0755 < "$script_cache"
    install_user_from_stdin "$desktop_dest" 0644 < "$desktop_cache"
    ok "Installed GNOME GTK4 Theme Switcher ${version}"
}

# -----------------------------------------------------------------------------
#  T3 Code
# -----------------------------------------------------------------------------
t3_desktop_body() {
    local desktop_bin=${1:-t3code-desktop}
    cat <<EOF
[Desktop Entry]
Name=T3 Code
Comment=T3 Code desktop app for coding agents
Exec=$TARGET_HOME/.local/bin/$desktop_bin %U
Terminal=false
Type=Application
Icon=t3code
StartupWMClass=com.t3tools.T3Code
MimeType=x-scheme-handler/t3code;x-scheme-handler/t3code-dev;
Categories=Development;
EOF
}

t3_service_body() {
    cat <<EOF
[Unit]
Description=T3 Code server
StartLimitIntervalSec=300
StartLimitBurst=5

[Service]
Type=simple
WorkingDirectory=%h
Environment=T3CODE_HOME=$TARGET_HOME/.t3
Environment=T3_BOOT_SERVICE_UNIT=t3code.service
ExecStart=$TARGET_HOME/.t3/runtime/versions/$1/t3 __service-launcher
KillMode=mixed
OOMPolicy=continue
Restart=always
RestartSec=5
CPUWeight=1000
IOWeight=1000
MemoryLow=1536M
OOMScoreAdjust=100
StandardOutput=append:$TARGET_HOME/.t3/userdata/logs/boot-service.log
StandardError=append:$TARGET_HOME/.t3/userdata/logs/boot-service.log

[Install]
WantedBy=default.target
EOF
}

install_t3_appimage() {
    local version appimage_url appimage_sha appimage dest
    version=$(need_val t3-code version)
    appimage_url=$(need_val t3-code appimage_url)
    appimage_sha=$(need_val t3-code appimage_sha256)
    appimage=$(need_first_word t3-code appimages)
    dest="$TARGET_HOME/Applications/$appimage"

    if [[ -f $dest && ! -L $dest ]] && sha256_matches "$dest" "$appimage_sha" && [[ -x $dest ]]; then
        info "T3 Code AppImage ${version} already installed: $dest"
        return 0
    fi
    if (( DRY_RUN )); then
        info "[dry-run] would install T3 Code AppImage ${version} to $dest"
        return 0
    fi

    ensure_owned_dir "$TARGET_HOME/Applications"
    [[ ! -L $dest ]] || die "Refusing symlinked AppImage destination: $dest"
    ensure_downloaded_verified "$appimage_url" "$appimage_sha" "$dest" \
        "T3 Code AppImage ${version}" --retry 5 --retry-all-errors --retry-delay 2
    run_as_user chmod 0755 "$dest"
    ok "Installed T3 Code AppImage ${version} to $dest"
}

install_t3_cli() {
    local version cli_url cli_sha cli_root cli_binary_sha cli_versions_rel
    local runtime_root runtime_dir archive stage src
    version=$(need_val t3-code version)
    cli_url=$(need_val t3-code cli_url)
    cli_sha=$(need_val t3-code cli_sha256)
    cli_root=$(need_val t3-code cli_archive_root)
    cli_binary_sha=$(need_val t3-code cli_binary_sha256)
    cli_versions_rel=$(need_val t3-code cli_versions_rel)
    runtime_root="$TARGET_HOME/$cli_versions_rel"
    runtime_dir="$runtime_root/$version"

    if [[ -d $runtime_dir && ! -L $runtime_dir ]] \
        && [[ -x $runtime_dir/t3 && ! -L $runtime_dir/t3 ]] \
        && sha256_matches "$runtime_dir/t3" "$cli_binary_sha" \
        && [[ -f $runtime_dir/.install-complete \
            && "$(cat "$runtime_dir/.install-complete" 2>/dev/null || true)" == "$version" ]]; then
        info "T3 Code CLI runtime ${version} already installed: $runtime_dir"
        return 0
    fi
    if (( DRY_RUN )); then
        info "[dry-run] would install T3 Code CLI runtime ${version} to $runtime_dir"
        return 0
    fi

    archive="$CACHE_DIR/t3-cli-${version}.tar.gz"
    fetch_verified "$cli_url" "$cli_sha" "$archive" "T3 Code CLI ${version}"
    assert_safe_archive "$archive" tar
    stage="$CACHE_DIR/t3-cli.extract"
    run_as_user rm -rf -- "$stage"
    ensure_owned_dir "$stage"
    run_as_user tar xzf "$archive" -C "$stage"
    src="$stage/$cli_root"
    [[ -d $src ]] || die "T3 Code CLI archive root missing: $cli_root"
    [[ -x $src/t3 ]] || die "T3 Code CLI binary missing in archive"
    sha256_matches "$src/t3" "$cli_binary_sha" || die "T3 Code CLI binary sha256 mismatch"
    [[ -f $src/client/index.html ]] || die "T3 Code CLI archive is incomplete (missing client/index.html)"

    ensure_owned_dir "$runtime_root"
    [[ ! -L $runtime_dir ]] || die "Refusing symlinked runtime dir: $runtime_dir"
    run_as_user rm -rf -- "$runtime_dir"
    run_as_user mv "$src" "$runtime_dir"
    run_as_user rm -rf -- "$stage"
    run_as_user chmod 0700 "$runtime_dir"
    install_user_content_string "$runtime_dir/.install-complete" 0644 "$version" \
        "T3 Code runtime completion marker"
    ok "Installed T3 Code CLI runtime ${version} to $runtime_dir"
}

install_t3_icons() {
    local version appimage icon_512_sha icon_256_sha
    local appimage_path icon_root icon512 icon256 stage png size dest rel
    version=$(need_val t3-code version)
    appimage=$(need_first_word t3-code appimages)
    icon_512_sha=$(need_val t3-code icon_512_sha256)
    icon_256_sha=$(need_val t3-code icon_256_sha256)
    appimage_path="$TARGET_HOME/Applications/$appimage"
    icon512="$TARGET_HOME/.local/share/icons/hicolor/512x512/apps/t3code.png"
    icon256="$TARGET_HOME/.local/share/icons/hicolor/256x256/apps/t3code.png"

    if [[ -f $icon512 && ! -L $icon512 ]] && sha256_matches "$icon512" "$icon_512_sha" \
        && [[ -f $icon256 && ! -L $icon256 ]] && sha256_matches "$icon256" "$icon_256_sha"; then
        info "T3 Code icons ${version} already installed and canonical."
        return 0
    fi
    if (( DRY_RUN )); then
        info "[dry-run] would extract and install T3 Code icons from $appimage_path"
        return 0
    fi

    [[ -x $appimage_path ]] || die "T3 Code AppImage missing; cannot extract icons: $appimage_path"
    stage="$CACHE_DIR/t3-icons.extract"
    run_as_user rm -rf -- "$stage"
    ensure_owned_dir "$stage"
    run_as_user bash -c 'cd "$1" && "$2" --appimage-extract "usr/share/icons/hicolor/*/apps/t3code.png"' \
        _ "$stage" "$appimage_path"
    icon_root="$stage/squashfs-root"
    icon512="$icon_root/usr/share/icons/hicolor/512x512/apps/t3code.png"
    icon256="$icon_root/usr/share/icons/hicolor/256x256/apps/t3code.png"
    [[ -f $icon512 && -f $icon256 ]] || die "T3 Code embedded icons missing from AppImage"
    sha256_matches "$icon512" "$icon_512_sha" || die "T3 Code 512 icon sha256 mismatch"
    sha256_matches "$icon256" "$icon_256_sha" || die "T3 Code 256 icon sha256 mismatch"

    while IFS= read -r png; do
        [[ -n $png ]] || continue
        rel=${png#"$icon_root/usr/share/icons/hicolor/"}
        size=${rel%%/*}
        dest="$TARGET_HOME/.local/share/icons/hicolor/$size/apps/t3code.png"
        ensure_owned_dir "$(dirname "$dest")"
        [[ ! -L $dest ]] || die "Refusing symlinked icon destination: $dest"
        run_as_user install -m 0644 "$png" "$dest"
    done < <(find "$icon_root/usr/share/icons/hicolor" -type f -name 't3code.png' | sort)
    run_as_user rm -rf -- "$stage"
    ok "Installed canonical T3 Code icons from AppImage ${version}"
}

install_t3_config() {
    local version service appimage desktop bins t3_cli_bin t3_desktop_bin
    local -a t3_bins=()
    local runtime_dir t3_bin desktop_path service_path wants_dir
    local t3_bin_quoted t3_desktop_home t3_desktop_home_quoted
    local t3_appimage t3_appimage_quoted
    version=$(need_val t3-code version)
    service=$(need_val t3-code service)
    appimage=$(need_first_word t3-code appimages)
    desktop=$(need_first_word t3-code desktops)
    bins=$(need_val t3-code bins)
    IFS=$' \t,' read -r -a t3_bins <<< "$bins"
    (( ${#t3_bins[@]} >= 2 )) \
        || die "t3-code bins must list CLI and desktop wrapper names"
    t3_cli_bin=${t3_bins[0]}
    t3_desktop_bin=${t3_bins[1]}
    runtime_dir="$TARGET_HOME/.t3/runtime/versions/$version"
    t3_bin="$runtime_dir/t3"
    desktop_path="$TARGET_HOME/.local/share/applications/$desktop"
    service_path="$TARGET_HOME/.config/systemd/user/$service"
    wants_dir="$TARGET_HOME/.config/systemd/user/default.target.wants"
    t3_desktop_home="$TARGET_HOME/.t3-desktop"
    t3_appimage="$TARGET_HOME/Applications/$appimage"
    t3_bin_quoted=$(local_apps_shell_quote "$t3_bin")
    t3_desktop_home_quoted=$(local_apps_shell_quote "$t3_desktop_home")
    t3_appimage_quoted=$(local_apps_shell_quote "$t3_appimage")

    install_user_content_string "$TARGET_HOME/.local/bin/$t3_cli_bin" 0755 \
        "$(printf '#!/bin/sh\nexec %s "$@"\n' "$t3_bin_quoted")" \
        "T3 Code CLI wrapper"
    install_user_content_string "$TARGET_HOME/.local/bin/$t3_desktop_bin" 0755 \
        "$(printf '#!/bin/sh\n# Launch T3 Code desktop app with its own T3 home so the background service can keep ~/.t3.\nif [ -z "${T3CODE_HOME:-}" ]; then\n    T3CODE_HOME=%s\nfi\nexport T3CODE_HOME\nexec %s "$@"\n' \
            "$t3_desktop_home_quoted" "$t3_appimage_quoted")" \
        "T3 Code desktop wrapper"
    install_user_content "$desktop_path" 0644 "T3 Code desktop entry" < <(t3_desktop_body "$t3_desktop_bin")
    install_user_content "$service_path" 0644 "T3 Code user service" < <(t3_service_body "$version")

    install_user_content_string \
        "$TARGET_HOME/.config/systemd/user.conf.d/90-t3code-protect.conf" 0644 \
        "$(printf '[Manager]\nDefaultOOMScoreAdjust=200')" \
        "T3 Code systemd user manager drop-in"
    install_user_content_string \
        "$TARGET_HOME/.config/systemd/user/${service}.d/90-t3code-protect.conf" 0644 \
        "$(printf '[Service]\nOOMScoreAdjust=-900')" \
        "T3 Code service drop-in"
    install_user_content_string \
        "$TARGET_HOME/.config/systemd/user/app.slice.d/90-t3code-protect.conf" 0644 \
        "$(printf '[Slice]\nMemoryLow=1536M')" \
        "T3 Code app.slice drop-in"
    install_user_content_string \
        "$TARGET_HOME/.config/systemd/user/init.scope.d/90-t3code-protect.conf" 0644 \
        "$(printf '[Scope]\nMemoryLow=256M')" \
        "T3 Code init.scope drop-in"

    ensure_user_symlink "$wants_dir/$service" "$service_path" "T3 Code user service enablement"
    if (( ! DRY_RUN )); then
        run_as_user_try systemctl --user daemon-reload || true
    fi
}

install_t3_code() {
    install_t3_appimage
    install_t3_cli
    install_t3_icons
    install_t3_config
}

# -----------------------------------------------------------------------------
#  OpenAI Codex CLI
# -----------------------------------------------------------------------------
codex_installed() {
    local standalone=$1 release_dir=$2 binary_sha=$3 current=$4 visible=$5
    [[ -d $release_dir && ! -L $release_dir ]] || return 1
    [[ -f $release_dir/codex-package.json && ! -L $release_dir/codex-package.json ]] || return 1
    [[ -x $release_dir/bin/codex && ! -L $release_dir/bin/codex ]] || return 1
    sha256_matches "$release_dir/bin/codex" "$binary_sha" || return 1
    local f
    for f in bin/codex-code-mode-host bin/codex-exec-server codex-path/rg codex-resources/bwrap; do
        [[ -f $release_dir/$f && -x $release_dir/$f && ! -L $release_dir/$f ]] || return 1
    done
    [[ -L $release_dir/codex && $(readlink "$release_dir/codex" 2>/dev/null || true) == "bin/codex" ]] || return 1
    [[ -L $current && $(readlink "$current" 2>/dev/null || true) == "$release_dir" ]] || return 1
    [[ -L $visible && $(readlink "$visible" 2>/dev/null || true) == "$standalone/current/bin/codex" ]] || return 1
}

install_codex() {
    local version target url sha binary_sha install_rel bin_name
    local standalone release_name release_dir current visible archive stage
    version=$(need_val codex version)
    target=$(need_val codex target)
    url=$(need_val codex url)
    sha=$(need_val codex sha256)
    binary_sha=$(need_val codex binary_sha256)
    install_rel=$(need_val codex install_rel)
    bin_name=$(need_first_word codex bins)
    standalone="$TARGET_HOME/$install_rel"
    release_name="${version}-${target}"
    release_dir="$standalone/releases/$release_name"
    current="$standalone/current"
    visible="$TARGET_HOME/.local/bin/$bin_name"

    if codex_installed "$standalone" "$release_dir" "$binary_sha" "$current" "$visible"; then
        info "Codex CLI ${version} already installed: $release_dir"
        return 0
    fi
    if (( DRY_RUN )); then
        info "[dry-run] would install Codex CLI ${version} to $release_dir and link $visible"
        return 0
    fi

    archive="$CACHE_DIR/codex-package-${version}-${target}.tar.gz"
    fetch_verified "$url" "$sha" "$archive" "Codex CLI ${version}"
    assert_safe_archive "$archive" tar

    local -a required_entries=(
        codex-package.json bin/codex bin/codex-code-mode-host
        bin/codex-exec-server codex-path/rg codex-resources/bwrap
    )
    local entries f
    entries=$(tar -tzf "$archive") || die "Could not list Codex CLI archive: $archive"
    for f in "${required_entries[@]}"; do
        if ! grep -Fxq -- "$f" <<< "$entries" \
            && ! grep -Fxq -- "./$f" <<< "$entries"; then
            die "Codex CLI archive missing $f"
        fi
    done

    ensure_owned_dir "$standalone" "$standalone/releases"
    stage="$standalone/.staging.${release_name}.$$"
    run_as_user rm -rf -- "$stage"
    ensure_owned_dir "$stage"
    if ! run_as_user_try tar xzf "$archive" -C "$stage"; then
        run_as_user rm -rf -- "$stage"
        die "Codex CLI archive extraction failed"
    fi
    local invalid=""
    for f in "${required_entries[@]}"; do
        if [[ ! -f $stage/$f || -L $stage/$f ]]; then
            invalid=$f
            break
        fi
    done
    if [[ -n $invalid ]]; then
        run_as_user rm -rf -- "$stage"
        die "Codex CLI archive layout is incomplete (missing $invalid)"
    fi
    if ! sha256_matches "$stage/bin/codex" "$binary_sha"; then
        run_as_user rm -rf -- "$stage"
        die "Codex CLI binary sha256 mismatch"
    fi
    for f in bin/codex bin/codex-code-mode-host bin/codex-exec-server codex-path/rg codex-resources/bwrap; do
        if ! run_as_user_try chmod 0755 "$stage/$f"; then
            run_as_user rm -rf -- "$stage"
            die "Could not mark Codex CLI component executable: $f"
        fi
    done
    if ! run_as_user_try ln -sf bin/codex "$stage/codex"; then
        run_as_user rm -rf -- "$stage"
        die "Could not create Codex CLI release symlink"
    fi

    [[ ! -L $release_dir ]] || die "Refusing symlinked release dir: $release_dir"
    if ! run_as_user_try rm -rf -- "$release_dir"; then
        run_as_user rm -rf -- "$stage"
        die "Could not replace Codex CLI release dir: $release_dir"
    fi
    if ! run_as_user_try mv "$stage" "$release_dir"; then
        run_as_user rm -rf -- "$stage"
        die "Could not move Codex CLI release into place: $release_dir"
    fi
    ensure_user_symlink "$current" "$release_dir" "Codex current release"
    ensure_user_symlink "$visible" "$standalone/current/bin/codex" "Codex launcher"
    ok "Installed Codex CLI ${version} to $release_dir"
}

# -----------------------------------------------------------------------------
#  Pi coding agent
# -----------------------------------------------------------------------------
pi_wrapper_body() {
    cat <<'EOF'
#!/bin/sh
case "$0" in
  */*) pi_launcher="$0" ;;
  *) pi_launcher=$(command -v "$0") || exit 127 ;;
esac
while [ -L "$pi_launcher" ]; do
  pi_link=$(readlink "$pi_launcher") || exit 1
  case "$pi_link" in
    /*) pi_launcher="$pi_link" ;;
    *) pi_launcher=${pi_launcher%/*}/$pi_link ;;
  esac
done
pi_bin_dir=${pi_launcher%/*}
pi_agent_dir=${pi_bin_dir%/*}
pi_current_file=$pi_agent_dir/install/current-version
if ! IFS= read -r pi_current_version < "$pi_current_file"; then
  printf 'Could not read managed Pi version from %s.\n' "$pi_current_file" >&2
  exit 1
fi
case "$pi_current_version" in
  ""|.|..|*[!0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz._+-]*)
    printf 'Managed Pi version file is invalid: %s\n' "$pi_current_file" >&2
    exit 1
    ;;
esac
pi_release_dir=$pi_agent_dir/install/releases/$pi_current_version
pi_release_bin=$pi_release_dir/node_modules/.bin/pi
if [ ! -x "$pi_release_bin" ]; then
  printf 'Managed Pi executable is missing: %s\n' "$pi_release_bin" >&2
  exit 1
fi
# Node.js installed by the Pi installer is not added to shell profiles, so put
# it on PATH for pi's shebang and for child processes: npm in pi update and
# commands run through pi's bash tool.
pi_node_bin=${XDG_DATA_HOME:-$HOME/.local/share}/pi-node/current/bin
if [ -x "$pi_node_bin/node" ]; then
  PATH=$pi_node_bin:$PATH
  export PATH
fi
PI_MANAGED_INSTALL_ROOT=$pi_agent_dir/install
export PI_MANAGED_INSTALL_ROOT
exec "$pi_release_bin" "$@"
EOF
}

pi_managed_json_body() {
    local entrypoint=${1:-$TARGET_HOME/.local/bin/pi}
    local entrypoint_json
    entrypoint_json=$(local_apps_json_quote "$entrypoint")
    cat <<EOF
{
  "kind": "pi-managed-install",
  "schemaVersion": 1,
  "layout": "releases-v1",
  "entrypoint": {
    "type": "symlink",
    "path": $entrypoint_json
  }
}
EOF
}

pi_release_installed() {
    local install_root=$1 version=$2 metadata_sha=$3 package_sha=$4 lock_sha=$5 cli_sha=$6
    local release_dir="$install_root/releases/$version"
    [[ -d $release_dir && ! -L $release_dir ]] || return 1
    [[ -f $release_dir/metadata.json && ! -L $release_dir/metadata.json ]] || return 1
    sha256_matches "$release_dir/metadata.json" "$metadata_sha" || return 1
    [[ -f $release_dir/package.json && ! -L $release_dir/package.json ]] || return 1
    sha256_matches "$release_dir/package.json" "$package_sha" || return 1
    [[ -f $release_dir/package-lock.json && ! -L $release_dir/package-lock.json ]] || return 1
    sha256_matches "$release_dir/package-lock.json" "$lock_sha" || return 1
    [[ -f $release_dir/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js ]] || return 1
    sha256_matches "$release_dir/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js" "$cli_sha" || return 1
    [[ -x $release_dir/node_modules/.bin/pi ]] || return 1
}

validate_pi_artifacts() {
    # validate_pi_artifacts <package.json> <package-lock.json> <version>
    python3 - "$1" "$2" "$3" <<'PY'
import json
import sys

package_json, package_lock, version = sys.argv[1:4]
with open(package_json, encoding="utf-8") as fh:
    pkg = json.load(fh)
with open(package_lock, encoding="utf-8") as fh:
    lock = json.load(fh)
pi_package = "@earendil-works/pi-coding-agent"
root = lock.get("packages", {}).get("")
pi_entry = lock.get("packages", {}).get(f"node_modules/{pi_package}", {})
if pkg.get("version") != version or pkg.get("dependencies", {}).get(pi_package) != version:
    raise SystemExit(f"managed installer package.json must describe {pi_package}@{version}")
if lock.get("lockfileVersion") != 3:
    raise SystemExit("managed installer package-lock.json must use lockfileVersion 3")
if lock.get("version") != version or root.get("version") != version \
    or root.get("dependencies", {}).get(pi_package) != version:
    raise SystemExit(f"managed installer package-lock.json root must describe {pi_package}@{version}")
if pi_entry.get("version") != version:
    raise SystemExit(f"managed installer package-lock.json does not include {pi_package}@{version}")
PY
}

install_pi() {
    local version metadata_url metadata_sha package_url package_sha lock_url lock_sha cli_sha install_rel bin_name
    local install_root release_dir current_version metadata_cache package_cache lock_cache
    local wrapper_path visible_path
    local stage installed_version
    version=$(need_val pi version)
    metadata_url=$(need_val pi metadata_url)
    metadata_sha=$(need_val pi metadata_sha256)
    package_url=$(need_val pi package_url)
    package_sha=$(need_val pi package_sha256)
    lock_url=$(need_val pi lock_url)
    lock_sha=$(need_val pi lock_sha256)
    cli_sha=$(need_val pi cli_sha256)
    install_rel=$(need_val pi install_rel)
    bin_name=$(need_first_word pi bins)
    install_root="$TARGET_HOME/$install_rel"
    release_dir="$install_root/releases/$version"
    current_version="$install_root/current-version"
    wrapper_path="$TARGET_HOME/.pi/agent/bin/pi"
    visible_path="$TARGET_HOME/.local/bin/$bin_name"

    if ! pi_release_installed "$install_root" "$version" "$metadata_sha" "$package_sha" "$lock_sha" "$cli_sha"; then
        if (( DRY_RUN )); then
            info "[dry-run] would install Pi ${version} release tree into $release_dir (npm ci)"
        else
            ensure_owned_dir "$install_root" "$install_root/releases" "$install_root/staging"
            ensure_owned_dir "$TARGET_HOME/.pi/agent/bin" "$TARGET_HOME/.local/bin"
            metadata_cache="$CACHE_DIR/pi-${version}-metadata.json"
            package_cache="$CACHE_DIR/pi-${version}-package.json"
            lock_cache="$CACHE_DIR/pi-${version}-package-lock.json"
            fetch_verified "$metadata_url" "$metadata_sha" "$metadata_cache" "Pi ${version} metadata"
            fetch_verified "$package_url" "$package_sha" "$package_cache" "Pi ${version} package.json"
            fetch_verified "$lock_url" "$lock_sha" "$lock_cache" "Pi ${version} package-lock.json"
            validate_pi_artifacts "$package_cache" "$lock_cache" "$version"

            stage="$install_root/staging/install-$$-$(date +%s)"
            run_as_user rm -rf -- "$stage"
            ensure_owned_dir "$stage"
            run_as_user cp "$metadata_cache" "$stage/metadata.json"
            run_as_user cp "$package_cache" "$stage/package.json"
            run_as_user cp "$lock_cache" "$stage/package-lock.json"
            run_as_user bash -c 'cd "$1" || exit 1; shift; exec "$@"' _ "$stage" \
                npm ci --ignore-scripts --omit=dev --include=optional \
                --no-fund --no-audit --progress=false
            [[ -x $stage/node_modules/.bin/pi ]] || die "npm ci did not create Pi executable"
            sha256_matches "$stage/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js" "$cli_sha" \
                || die "Installed Pi CLI sha256 mismatch"
            installed_version=$(run_as_user_capture "$stage/node_modules/.bin/pi" --version || true)
            [[ $installed_version == "$version" ]] \
                || die "Pi smoke test returned '${installed_version:-<empty>}', expected $version"
            [[ ! -L $release_dir ]] || die "Refusing symlinked Pi release dir: $release_dir"
            run_as_user rm -rf -- "$release_dir"
            run_as_user mv "$stage" "$release_dir"
            ok "Installed Pi ${version} release tree: $release_dir"
        fi
    else
        info "Pi ${version} release tree already installed: $release_dir"
    fi

    ensure_owned_dir "$install_root" "$TARGET_HOME/.pi/agent/bin" "$TARGET_HOME/.local/bin"
    install_user_content "$wrapper_path" 0755 "Pi managed launcher" < <(pi_wrapper_body)
    install_user_content_string "$current_version" 0644 "$version" "Pi current-version"
    install_user_content "$install_root/managed-install.json" 0644 \
        "Pi managed-install marker" < <(pi_managed_json_body "$visible_path")
    ensure_user_symlink "$visible_path" "$wrapper_path" "Pi launcher symlink"
}

main() {
    parse_args "$@"
    stage_init "GNOME Stage 14 — pinned local / third-party apps"
    detect_target_user
    require_pkg_file "$LOCAL_APPS_FILE"
    local_apps_validate_manifest "$LOCAL_APPS_FILE" \
        || die "Invalid local-apps manifest: $LOCAL_APPS_FILE"
    require_cmds python3 tar sha256sum curl node npm
    CACHE_DIR="$TARGET_HOME/.cache/fedora-local-apps"

    step "Stage 14 RPM dependencies"
    install_pkg_section "$LOCAL_APPS_FILE" deps --no-weak-deps

    step "Antigravity IDE (system /opt)"
    install_antigravity_ide
    step "Antigravity App (user-local)"
    install_antigravity_app
    step "Antigravity CLI (agy)"
    install_agy
    step "GNOME GTK4 Theme Switcher"
    install_gnome_gtk4_theme_switcher
    step "T3 Code (AppImage + CLI + icons + service)"
    install_t3_code
    step "OpenAI Codex CLI"
    install_codex
    step "Pi coding agent"
    install_pi

    stage_done "Stage 14 complete — pinned local apps"
}
