#!/usr/bin/env bash
# =============================================================================
#  99-verify.sh  (GNOME edition)
#  Final verification for the GNOME edition setup
#
#  Usage: sudo ./scripts/fedora/99-verify.sh [--dry-run]
# =============================================================================
set -euo pipefail

# shellcheck disable=SC2034  # read by sourced lib helpers
DRY_RUN=0

usage() {
    cat <<EOF
Usage: sudo $0 [--dry-run]
EOF
}

# shellcheck disable=SC2034  # DRY_RUN is read by sourced lib helpers
for a in "$@"; do
    case $a in
        --dry-run) DRY_RUN=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $a" >&2; usage >&2; exit 1 ;;
    esac
done

# shellcheck source=../../lib/fedora/common.sh
source "$(dirname "$(readlink -f "$0")")/../../lib/fedora/common.sh"

# shellcheck disable=SC2034  # read by lib/fedora/user.sh when building commands
USER_RUN_DBUS=1

cmds_present() {
    local c
    for c in "$@"; do
        command -v "$c" &>/dev/null || return 1
    done
}

user_cmds_present() {
    local bin_dir=$1; shift
    local c
    for c in "$@"; do
        [[ -x "$bin_dir/$c" ]] || return 1
    done
}

ini_get() {
    local file=$1 section=$2 key=$3
    [[ -f $file ]] || return 0
    awk -v want="[$section]" -v key="$key" '
        {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            sub(/[[:space:]]+$/, "", line)
        }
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
    ' "$file" 2>/dev/null
}

LOCAL_APPS_DOC="$ROOT_DIR/manifests/fedora-local-apps.ini"

local_apps_ide_ok() {
    local dir bin_sha icon_name icon_sha desktop icon opt_dir system_bin
    opt_dir=$(local_app_first_word "$LOCAL_APPS_DOC" antigravity-ide system_opt_dirs)
    dir="/opt/$opt_dir"
    bin_sha=$(local_app_get "$LOCAL_APPS_DOC" antigravity-ide binary_sha256)
    icon_name=$(local_app_get "$LOCAL_APPS_DOC" antigravity-ide icon_name)
    icon_sha=$(local_app_get "$LOCAL_APPS_DOC" antigravity-ide icon_sha256)
    desktop=$(local_app_first_word "$LOCAL_APPS_DOC" antigravity-ide system_desktops)
    system_bin=$(local_app_first_word "$LOCAL_APPS_DOC" antigravity-ide system_bins)
    [[ -n $opt_dir && -x $dir/antigravity-ide && -x $dir/bin/antigravity-ide ]] || return 1
    sha256_matches "$dir/antigravity-ide" "$bin_sha" || return 1
    [[ -f $dir/chrome-sandbox && $(stat -c '%a %u:%g' "$dir/chrome-sandbox" 2>/dev/null || true) == "4755 0:0" ]] || return 1
    [[ -L "/usr/local/bin/$system_bin" \
        && $(readlink "/usr/local/bin/$system_bin" 2>/dev/null || true) == "$dir/bin/antigravity-ide" ]] || return 1
    icon="/usr/share/icons/hicolor/scalable/apps/$icon_name"
    [[ -f $icon ]] && sha256_matches "$icon" "$icon_sha" || return 1
    [[ -f "/usr/share/applications/$desktop" ]]
}

local_apps_app_ok() {
    local dir app_dir_name binary_name bin_sha asar_sha icon_name icon_sha desktop bins bin
    local -a bin_list=()
    app_dir_name=$(local_app_first_word "$LOCAL_APPS_DOC" antigravity-app app_dirs)
    dir="$TARGET_HOME/.local/opt/$app_dir_name"
    binary_name=$(local_app_get "$LOCAL_APPS_DOC" antigravity-app binary_name)
    bin_sha=$(local_app_get "$LOCAL_APPS_DOC" antigravity-app binary_sha256)
    asar_sha=$(local_app_get "$LOCAL_APPS_DOC" antigravity-app asar_sha256)
    icon_name=$(local_app_get "$LOCAL_APPS_DOC" antigravity-app icon_name)
    icon_sha=$(local_app_get "$LOCAL_APPS_DOC" antigravity-app icon_sha256)
    desktop=$(local_app_first_word "$LOCAL_APPS_DOC" antigravity-app desktops)
    bins=$(local_app_get "$LOCAL_APPS_DOC" antigravity-app bins)
    [[ -n $app_dir_name && -x $dir/$binary_name && -f $dir/resources/app.asar ]] || return 1
    sha256_matches "$dir/$binary_name" "$bin_sha" || return 1
    sha256_matches "$dir/resources/app.asar" "$asar_sha" || return 1
    sha256_matches "$TARGET_HOME/.local/share/icons/hicolor/512x512/apps/$icon_name" "$icon_sha" || return 1
    [[ -f "$TARGET_HOME/.local/share/applications/$desktop" ]] || return 1
    IFS=$' \t,' read -r -a bin_list <<< "$bins"
    for bin in "${bin_list[@]}"; do
        [[ -L "$TARGET_HOME/.local/bin/$bin" \
            && $(readlink "$TARGET_HOME/.local/bin/$bin" 2>/dev/null || true) == "$dir/$binary_name" ]] || return 1
    done
}

local_apps_agy_ok() {
    local bin_sha bin
    bin_sha=$(local_app_get "$LOCAL_APPS_DOC" agy binary_sha256)
    bin=$(local_app_first_word "$LOCAL_APPS_DOC" agy bins)
    sha256_matches "$TARGET_HOME/.local/bin/$bin" "$bin_sha"
}

local_apps_gtk4_ok() {
    local script_sha desktop_sha script desktop
    script_sha=$(local_app_get "$LOCAL_APPS_DOC" gnome-gtk4-theme-switcher script_sha256)
    desktop_sha=$(local_app_get "$LOCAL_APPS_DOC" gnome-gtk4-theme-switcher desktop_sha256)
    script=$(local_app_first_word "$LOCAL_APPS_DOC" gnome-gtk4-theme-switcher bins)
    desktop=$(local_app_first_word "$LOCAL_APPS_DOC" gnome-gtk4-theme-switcher desktops)
    sha256_matches "$TARGET_HOME/.local/bin/$script" "$script_sha"         && sha256_matches "$TARGET_HOME/.local/share/applications/$desktop" "$desktop_sha"
}

local_apps_t3_ok() {
    local version appimage appimage_sha cli_sha cli_versions_rel runtime desktop service dropin bins bin
    local -a bin_list=()
    version=$(local_app_get "$LOCAL_APPS_DOC" t3-code version)
    appimage=$(local_app_first_word "$LOCAL_APPS_DOC" t3-code appimages)
    appimage_sha=$(local_app_get "$LOCAL_APPS_DOC" t3-code appimage_sha256)
    cli_sha=$(local_app_get "$LOCAL_APPS_DOC" t3-code cli_binary_sha256)
    cli_versions_rel=$(local_app_get "$LOCAL_APPS_DOC" t3-code cli_versions_rel)
    runtime="$TARGET_HOME/$cli_versions_rel/$version"
    desktop=$(local_app_first_word "$LOCAL_APPS_DOC" t3-code desktops)
    service=$(local_app_get "$LOCAL_APPS_DOC" t3-code service)
    bins=$(local_app_get "$LOCAL_APPS_DOC" t3-code bins)
    sha256_matches "$TARGET_HOME/Applications/$appimage" "$appimage_sha" || return 1
    sha256_matches "$runtime/t3" "$cli_sha" || return 1
    [[ -f $runtime/.install-complete ]] || return 1
    [[ -f "$TARGET_HOME/.local/share/applications/$desktop" ]] || return 1
    [[ -f "$TARGET_HOME/.config/systemd/user/$service" ]] || return 1
    IFS=$' \t,' read -r -a bin_list <<< "$bins"
    for bin in "${bin_list[@]}"; do
        [[ -x "$TARGET_HOME/.local/bin/$bin" ]] || return 1
    done
    for dropin in "$TARGET_HOME/.config/systemd/user.conf.d/90-t3code-protect.conf"         "$TARGET_HOME/.config/systemd/user/${service}.d/90-t3code-protect.conf"         "$TARGET_HOME/.config/systemd/user/app.slice.d/90-t3code-protect.conf"         "$TARGET_HOME/.config/systemd/user/init.scope.d/90-t3code-protect.conf"; do
        [[ -f $dropin ]] || return 1
    done
}

local_apps_codex_ok() {
    local version target standalone release bin_sha bin
    version=$(local_app_get "$LOCAL_APPS_DOC" codex version)
    target=$(local_app_get "$LOCAL_APPS_DOC" codex target)
    standalone="$TARGET_HOME/$(local_app_get "$LOCAL_APPS_DOC" codex install_rel)"
    release="$standalone/releases/${version}-${target}"
    bin_sha=$(local_app_get "$LOCAL_APPS_DOC" codex binary_sha256)
    bin=$(local_app_first_word "$LOCAL_APPS_DOC" codex bins)
    sha256_matches "$release/bin/codex" "$bin_sha" || return 1
    [[ -L $release/codex && -L $standalone/current && -L "$TARGET_HOME/.local/bin/$bin" ]]
}

local_apps_pi_ok() {
    local version install_root current_ver cli_sha release wrapper bin
    version=$(local_app_get "$LOCAL_APPS_DOC" pi version)
    install_root="$TARGET_HOME/$(local_app_get "$LOCAL_APPS_DOC" pi install_rel)"
    release="$install_root/releases/$version"
    cli_sha=$(local_app_get "$LOCAL_APPS_DOC" pi cli_sha256)
    wrapper="$TARGET_HOME/.pi/agent/bin/pi"
    bin=$(local_app_first_word "$LOCAL_APPS_DOC" pi bins)
    sha256_matches "$release/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js" "$cli_sha" || return 1
    [[ -f $release/metadata.json && -f $release/package.json && -f $release/package-lock.json ]] || return 1
    current_ver=$(cat "$install_root/current-version" 2>/dev/null || true)
    [[ $current_ver == "$version" && -x $wrapper && -L "$TARGET_HOME/.local/bin/$bin" ]]
}

gsettings_value_is() {
    local schema=$1 key=$2 want=$3 got
    got=$(gnome_get_gsettings "$schema" "$key")
    [[ $got == "$want" ]]
}

shell_extension_enabled() {
    local uuid=$1 exts
    exts=$(gnome_get_gsettings org.gnome.shell enabled-extensions)
    [[ $exts == *"'${uuid}'"* ]]
}

schemadir_gsettings_value_is() {
    local schemadir=$1 schema=$2 key=$3 want=$4 got
    got=$(run_as_user_capture gsettings --schemadir "$schemadir" get "$schema" "$key" || true)
    [[ $got == "$want" ]]
}

extension_installed() {
    local uuid=$1
    shift
    local ext_dir="$TARGET_HOME/.local/share/gnome-shell/extensions/$uuid" path
    [[ -f $ext_dir/metadata.json && -f $ext_dir/extension.js ]] || return 1
    for path in "$@"; do
        [[ -e "$ext_dir/$path" ]] || return 1
    done
}

extension_with_schemas_installed() {
    local uuid=$1
    shift
    extension_installed "$uuid" schemas/gschemas.compiled "$@"
}

search_providers_configured() {
    local disabled enabled order
    disabled=$(gnome_get_gsettings org.gnome.desktop.search-providers disabled)
    enabled=$(gnome_get_gsettings org.gnome.desktop.search-providers enabled)
    order=$(gnome_get_gsettings org.gnome.desktop.search-providers sort-order)
    [[ $disabled == "['org.gnome.Boxes.desktop', 'org.gnome.seahorse.Application.desktop', 'org.gnome.Software.desktop', 'org.gnome.Calendar.desktop', 'org.mozilla.firefox.desktop', 'org.gnome.clocks.desktop', 'org.gnome.Characters.desktop']" ]] || return 1
    [[ $enabled == "@as []" || $enabled == "[]" ]] || return 1
    [[ $order == "['org.gnome.Calculator.desktop', 'org.gnome.Nautilus.desktop', 'org.gnome.Settings.desktop', 'org.gnome.GPaste.Ui.desktop', 'org.gnome.Contacts.desktop']" ]]
}

quick_settings_super_s_cleared() {
    local got
    got=$(gnome_get_gsettings org.gnome.shell.keybindings toggle-quick-settings)
    [[ $got == "@as []" || $got == "[]" ]]
}

launchpad_search_shortcut_configured() {
    local schemadir="$TARGET_HOME/.local/share/gnome-shell/extensions/launchpad-search@mateusseiboth.github.io/schemas"
    schemadir_gsettings_value_is "$schemadir" \
        org.gnome.shell.extensions.launchpad-search toggle-launcher "['<Super>s']"
}

dynamic_music_pill_settings_configured() {
    local schemadir="$TARGET_HOME/.local/share/gnome-shell/extensions/dynamic-music-pill@andbal/schemas"
    schemadir_gsettings_value_is "$schemadir" \
        org.gnome.shell.extensions.dynamic-music-pill enable-lyrics true || return 1
    schemadir_gsettings_value_is "$schemadir" \
        org.gnome.shell.extensions.dynamic-music-pill lyric-fade-enable false || return 1
    schemadir_gsettings_value_is "$schemadir" \
        org.gnome.shell.extensions.dynamic-music-pill panel-pill-width 250 || return 1
    schemadir_gsettings_value_is "$schemadir" \
        org.gnome.shell.extensions.dynamic-music-pill pill-dynamic-width false || return 1
    schemadir_gsettings_value_is "$schemadir" \
        org.gnome.shell.extensions.dynamic-music-pill pill-enable-word-level false || return 1
    schemadir_gsettings_value_is "$schemadir" \
        org.gnome.shell.extensions.dynamic-music-pill pill-width 250 || return 1
    schemadir_gsettings_value_is "$schemadir" \
        org.gnome.shell.extensions.dynamic-music-pill position-mode 1 || return 1
    schemadir_gsettings_value_is "$schemadir" \
        org.gnome.shell.extensions.dynamic-music-pill scroll-text false || return 1
    schemadir_gsettings_value_is "$schemadir" \
        org.gnome.shell.extensions.dynamic-music-pill target-container 2
}

quick_settings_audio_panel_order_configured() {
    local schemadir="$TARGET_HOME/.local/share/gnome-shell/extensions/quick-settings-audio-panel@rayzeq.github.io/schemas"
    [[ -f $schemadir/gschemas.compiled ]] || return 0
    schemadir_gsettings_value_is "$schemadir" \
        org.gnome.shell.extensions.quick-settings-audio-panel widgets-order \
        "['profile-switcher', 'output-volume-slider', 'perdevice-volume-sliders', 'balance-slider', 'input-volume-slider', 'applications-volume-sliders', 'mpris-controllers']"
}

gnome_custom_shortcut_ok() {
    local id=$1 binding=$2 command=$3 schema got_binding got_command
    schema=$(gnome_custom_keybinding_schema "$id")
    got_binding=$(gnome_get_gsettings "$schema" binding)
    got_command=$(gnome_get_gsettings "$schema" command)
    [[ $got_binding == "$(gvariant_string "$binding")" \
        && $got_command == "$(gvariant_string "$command")" ]]
}

gnome_custom_shortcuts_registered() {
    local ids=(terminal project_terminal)
    local list id path
    list=$(gnome_get_gsettings org.gnome.settings-daemon.plugins.media-keys custom-keybindings)
    for id in "${ids[@]}"; do
        path=$(gnome_custom_keybinding_path "$id")
        [[ $list == *"'${path}'"* ]] || return 1
    done
}

gnome_custom_shortcuts_no_conflicts() {
    local ids=(terminal project_terminal)
    local id binding schema norm
    local -A seen=()
    local list path other_binding other_norm
    for id in "${ids[@]}"; do
        schema=$(gnome_custom_keybinding_schema "$id")
        binding=$(gnome_get_gsettings "$schema" binding)
        binding=${binding#\'}
        binding=${binding%\'}
        [[ -n $binding ]] || return 1
        gnome_binding_is_reserved "$binding" && return 1
        norm=$(gnome_binding_normalize "$binding")
        [[ -z ${seen[$norm]:-} ]] || return 1
        seen[$norm]=1
    done
    list=$(gnome_get_gsettings org.gnome.settings-daemon.plugins.media-keys custom-keybindings)
    while IFS= read -r path; do
        [[ -n $path ]] || continue
        [[ $path == /org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/offensive_box_setup_* ]] && continue
        other_binding=$(gnome_get_gsettings \
            "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${path}" binding)
        other_binding=${other_binding#\'}
        other_binding=${other_binding%\'}
        [[ -n $other_binding ]] || continue
        other_norm=$(gnome_binding_normalize "$other_binding")
        [[ -z ${seen[$other_norm]:-} ]] || return 1
    done < <(printf '%s\n' "$list" | grep -oE "'[^']*'" | tr -d "'")
    return 0
}

run_or_raise_extension_installed() {
    local ext_dir="$TARGET_HOME/.local/share/gnome-shell/extensions/run-or-raise@edvard.cz"
    [[ -f $ext_dir/metadata.json && -f $ext_dir/extension.js \
        && -f $ext_dir/schemas/gschemas.compiled ]]
}

run_or_raise_shortcuts_configured() {
    local conf="$TARGET_HOME/.config/run-or-raise/shortcuts.conf"
    [[ -f $conf ]] || return 1
    grep -qxF "<Super>b,$TARGET_HOME/.local/opt/burpsuite/BurpSuite,install4j-burp-StartBurp," "$conf" || return 1
    grep -qxF "<Super><Shift>t,$TARGET_HOME/.local/bin/t3code-desktop,com.t3tools.T3Code," "$conf" || return 1
    grep -qxF "<Super><Shift>a,$TARGET_HOME/.local/opt/antigravity/antigravity-app,antigravity-app," "$conf" || return 1
    grep -qxF "<Super><Shift>i,/opt/antigravity-ide/antigravity-ide,Antigravity," "$conf"
}

run_or_raise_shortcuts_no_conflicts() {
    local conf="$TARGET_HOME/.config/run-or-raise/shortcuts.conf"
    [[ -f $conf ]] || return 1
    local -A seen=()
    local line chord norm
    while IFS= read -r line || [[ -n $line ]]; do
        [[ $line =~ ^[[:space:]]*$ || $line =~ ^[[:space:]]*# ]] && continue
        chord=${line%%,*}
        chord=${chord%% *}
        chord=${chord%%:*}
        [[ -n $chord ]] || return 1
        gnome_binding_is_reserved "$chord" && return 1
        norm=$(gnome_binding_normalize "$chord")
        [[ -z ${seen[$norm]:-} ]] || return 1
        seen[$norm]=1
    done < "$conf"
    local list path binding other_norm
    list=$(gnome_get_gsettings org.gnome.settings-daemon.plugins.media-keys custom-keybindings)
    while IFS= read -r path; do
        [[ -n $path ]] || continue
        binding=$(gnome_get_gsettings \
            "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${path}" binding)
        binding=${binding#\'}
        binding=${binding%\'}
        [[ -n $binding ]] || continue
        other_norm=$(gnome_binding_normalize "$binding")
        [[ -z ${seen[$other_norm]:-} ]] || return 1
    done < <(printf '%s\n' "$list" | grep -oE "'[^']*'" | tr -d "'")
    return 0
}

gpaste_daemon_active() {
    [[ -S /run/user/$TARGET_UID/bus ]] || return 1
    if run_as_user_capture systemctl --user is-active --quiet org.gnome.GPaste.service; then
        return 0
    fi
    # Fallback when experimental-meta-daemon=true: the GNOME Shell extension
    # owns the daemon instead of the standalone user service.
    pgrep -u "$TARGET_UID" -x gpaste-daemon >/dev/null 2>&1
}

uresourced_session_low_is_1g() {
    local val
    [[ -S /run/user/$TARGET_UID/bus ]] || return 1
    val=$(run_as_user_capture systemctl --user show session.slice -p MemoryLow --value || true)
    [[ $val == "$MEMORY_LOW_BYTES" ]]
}

swapfile_exists_8g_mode600() {
    [[ -f $SWAPFILE && ! -L $SWAPFILE ]] || return 1
    [[ $(stat -c %s "$SWAPFILE" 2>/dev/null) == "$SWAP_SIZE_BYTES" ]] || return 1
    [[ $(stat -c %a "$SWAPFILE" 2>/dev/null) == 600 ]]
}

swapfile_active_prio10() {
    swapon --show=NAME,PRIO --noheadings 2>/dev/null \
        | awk -v p="$SWAPFILE" -v pri="$SWAP_PRIORITY" '$1 == p && $2 == pri { found=1 } END { exit !found }'
}

fstab_swapfile_prio10() {
    awk -v p="$SWAPFILE" -v want="pri=${SWAP_PRIORITY}" '
        $1 == p {
            n = split($4, opts, ",")
            for (i = 1; i <= n; i++) if (opts[i] == want) ok = 1
        }
        END { exit !ok }
    ' /etc/fstab 2>/dev/null
}

btrfs_swapfile_valid() {
    btrfs inspect-internal map-swapfile "$SWAPFILE" >/dev/null 2>&1
}

systemd_oomd_kept() {
    systemctl is-active --quiet systemd-oomd 2>/dev/null || return 1
    ! rpm -q --quiet earlyoom 2>/dev/null
}

main() {
    # shellcheck disable=SC2034  # read by init_logging in lib/fedora/common.sh
    NO_SETUP_LOCK=1
    verify_init
    stage_init
    detect_target_user
    load_pentest_vars
    local target_home target_bin
    target_home=$TARGET_HOME
    target_bin="$target_home/.local/bin"
    banner "GNOME setup verification"

    step "System / desktop"
    check "Fedora 45"                      bash -c 'grep -qE "^VERSION_ID=\"?45\"?$" /etc/os-release'
    check "GNOME Shell installed"          rpm -q gnome-shell
    soft_check "GNOME session file present" test -f /usr/share/wayland-sessions/gnome.desktop
    info "  GPU: $(gpu_summary)"

    step "GPU driver"
    if nvidia_module_loaded; then
        if nvidia_smi_works; then
            ok "NVIDIA driver loaded and nvidia-smi works"
            PASS=$((PASS + 1))
        else
            err "nvidia module loaded but nvidia-smi failed"
            FAIL=$((FAIL + 1))
        fi
    else
        ok "No nvidia kernel module loaded — using nouveau/NVK (expected for GT 710)"
        PASS=$((PASS + 1))
    fi

    step "Repositories"
    check "rpmfusion-free enabled"          repo_enabled rpmfusion-free
    check "rpmfusion-nonfree enabled"       repo_enabled rpmfusion-nonfree
    check "rpmfusion-free-tainted enabled"  repo_enabled rpmfusion-free-tainted
    check "rpmfusion-nonfree-tainted enabled" repo_enabled rpmfusion-nonfree-tainted
    check "fedora-cisco-openh264 enabled"   repo_enabled fedora-cisco-openh264

    step "Media / codecs"
    check "ffmpeg (full, RPM Fusion)"       rpm -q ffmpeg
    check "gstreamer bad-freeworld"         rpm -q gstreamer1-plugins-bad-freeworld
    check "gstreamer ugly"                  rpm -q gstreamer1-plugins-ugly
    check "libdvdcss"                       rpm -q libdvdcss
    check "VLC"                             rpm -q vlc
    check "OpenH264 (mozilla-openh264)"     rpm -q mozilla-openh264

    step "Fonts"
    check "Arabic font: Amiri"              bash -c 'fc-list 2>/dev/null | grep -qi amiri'
    check "Arabic font: Noto Sans Arabic"   bash -c 'fc-list 2>/dev/null | grep -qi "Noto Sans Arabic"'
    check "Arabic/mono font: Cascadia Code" bash -c 'fc-list 2>/dev/null | grep -qi "Cascadia Code"'
    check "Coding font: JetBrains Mono"     bash -c 'fc-list 2>/dev/null | grep -qi "JetBrains Mono"'

    step "Apps (soft checks)"
    soft_check "Firefox"                    rpm -q firefox
    soft_check "GIMP"                       rpm -q gimp
    soft_check "Telegram Desktop"           rpm -q telegram-desktop
    soft_check "Archive manager (file-roller)" rpm -q file-roller
    soft_check "yt-dlp"                     rpm -q yt-dlp
    soft_check "Seahorse"                   rpm -q seahorse
    soft_check "LibreOffice Writer"         rpm -q libreoffice-writer
    soft_check "LibreOffice Draw"           rpm -q libreoffice-draw
    soft_check "LibreOffice Arabic langpack" rpm -q libreoffice-langpack-ar
    soft_check "Xournal++"                  rpm -q xournalpp
    soft_check "Flameshot"                  rpm -q flameshot
    soft_check "Remmina"                    rpm -q remmina
    soft_check "GNOME Papers (PDF)"         rpm -q papers
    soft_check "optional: Spotify (Flatpak)" flatpak info --system com.spotify.Client
    soft_check "optional: Spicetify CLI"    test -x "$target_home/.spicetify/spicetify"
    soft_check "optional: Vencord installer CLI" test -x "$target_home/.local/bin/vencord-installer"
    soft_check "optional: Vencord installed" test -f "$target_home/.config/Vencord/dist/patcher.js"
    soft_check "optional: Discord patched with Vencord" vencord_patched "$target_home"

    step "Development tools"
    local cmd
    for cmd in gcc g++ cmake ninja meson make python3 pip3 npm yarn uv go git gh rg fd fzf zoxide eza bat tmux nvim jq yq podman podman-compose distrobox shellcheck strace gdb; do
        check "command: $cmd" command -v "$cmd"
    done
    soft_check "optional: java" command -v java
    soft_check "optional: code" command -v code
    soft_check "optional: mariadb" rpm -q mariadb-server
    soft_check "optional: valkey/redis" rpm -q valkey

    step "Shell (zsh + autosuggestions)"
    check "zsh"                             rpm -q zsh
    check "zsh-autosuggestions"             rpm -q zsh-autosuggestions
    soft_check "zsh-syntax-highlighting"    rpm -q zsh-syntax-highlighting
    check "login shell for ${TARGET_USER} is zsh" \
        bash -c "getent passwd '$TARGET_USER' | cut -d: -f7 | grep -q 'zsh$'"
    check ".zshrc installed for ${TARGET_USER}" \
        grep -q 'zsh-autosuggestions' "$target_home/.zshrc"
    check ".zshrc Delete key binding (delete-char)" \
        grep -q "delete-char" "$target_home/.zshrc"

    step "Terminal (kitty + GNOME default)"
    check "kitty"                           rpm -q kitty
    check "kitty nightly app (bidi) for ${TARGET_USER}" \
        test -x "$target_home/.local/kitty.app/bin/kitty"
    check "kitty nightly bundles FriBidi" \
        bash -c "compgen -G '$target_home/.local/kitty.app/lib/libfribidi.so*' >/dev/null"
    check "kitty/kitten symlinks point to nightly app" \
        bash -c "[[ \$(readlink -f '$target_home/.local/bin/kitty') == '$target_home/.local/kitty.app/bin/kitty' && \$(readlink -f '$target_home/.local/bin/kitten') == '$target_home/.local/kitty.app/bin/kitten' ]]"
    check "user kitty.desktop points to nightly app" \
        grep -qxF "Exec=$target_home/.local/kitty.app/bin/kitty" \
            "$target_home/.local/share/applications/kitty.desktop"
    check ".zshrc enables kitty bidi mode (CSI 8 h)" \
        grep -qF '\e[8h\e[?2501h' "$target_home/.zshrc"
    soft_check "xdg-terminal-exec (repo RPM)" rpm -q xdg-terminal-exec
    check "kitty config installed for ${TARGET_USER}" \
        test -f "$target_home/.config/kitty/kitty.conf"
    check "kitty background image configured + installed" \
        bash -c "grep -q '^background_image itachi.jpg$' '$target_home/.config/kitty/kitty.conf' && test -f '$target_home/.config/kitty/itachi.jpg'"
    check "kitty Arabic font mapping (Cascadia Code)" \
        grep -q 'symbol_map.*Cascadia Code' "$target_home/.config/kitty/kitty.conf"
    check "kitty Arabic fallback mapping (Noto Sans Arabic)" \
        grep -q 'symbol_map.*Noto Sans Arabic' "$target_home/.config/kitty/kitty.conf"
    check "kitty shortcuts configured (clipboard + tabs/windows + right-click paste)" \
        bash -c "grep -q 'ctrl+shift+c copy_selection_or_last_command_output' '$target_home/.config/kitty/kitty.conf' && grep -q 'mouse_map right press ungrabbed paste_from_clipboard' '$target_home/.config/kitty/kitty.conf' && grep -q 'ctrl+shift+t new_tab' '$target_home/.config/kitty/kitty.conf' && grep -q 'ctrl+shift+n new_os_window' '$target_home/.config/kitty/kitty.conf'"
    check "xdg-terminals.list prefers kitty" \
        grep -q '^kitty\.desktop$' "$target_home/.config/xdg-terminals.list"
    check "environment.d TERMINAL=kitty" \
        grep -q '^TERMINAL=kitty$' "$target_home/.config/environment.d/10-terminal.conf"
    check "environment.d SHELL=/usr/bin/zsh" \
        grep -q '^SHELL=/usr/bin/zsh$' "$target_home/.config/environment.d/10-shell.conf"
    check "Nerd Font symbol fonts installed for ${TARGET_USER}" \
        test -f "$target_home/.local/share/fonts/kitty-nerd-symbols/SymbolsNerdFont-Regular.ttf"
    soft_check "GNOME default terminal exec is kitty" \
        gsettings_value_is org.gnome.desktop.default-applications.terminal exec "'kitty'"

    step "Clipboard history (GPaste)"
    check "GPaste clipboard manager installed" rpm -q gpaste
    check "GPaste GNOME Shell extension installed" rpm -q gnome-shell-extension-gpaste
    check "GPaste extension enabled for ${TARGET_USER}" \
        shell_extension_enabled "GPaste@gnome-shell-extensions.gnome.org"
    check "GPaste history shortcut is Super+V" \
        gsettings_value_is org.gnome.GPaste show-history "'<Super>v'"
    check "GNOME notifications shortcut is Super+M" \
        gsettings_value_is org.gnome.shell.keybindings toggle-message-tray "['<Super>m']"
    soft_check "GPaste daemon active (relogin if pending)" gpaste_daemon_active

    step "Pinned local apps (soft checks, opt-in Stage 14)"
    soft_check "optional: Antigravity IDE (/opt + launcher + desktop + icon)" local_apps_ide_ok
    soft_check "optional: Antigravity App (user-local + desktop + icon)" local_apps_app_ok
    soft_check "optional: Antigravity CLI (agy)" local_apps_agy_ok
    soft_check "optional: GNOME GTK4 Theme Switcher" local_apps_gtk4_ok
    soft_check "optional: T3 Code (AppImage + CLI runtime + service + drop-ins)" local_apps_t3_ok
    soft_check "optional: OpenAI Codex CLI (pinned release tree)" local_apps_codex_ok
    soft_check "optional: Pi coding agent (managed release tree)" local_apps_pi_ok

    step "Virtualization"
    check "virt-manager"                    rpm -q virt-manager
    check "qemu-kvm"                        rpm -q qemu-kvm
    check "libvirt-daemon-kvm"              rpm -q libvirt-daemon-kvm
    soft_check "virt-install"               command -v virt-install
    soft_check "virt-viewer"                command -v virt-viewer
    check "user ${TARGET_USER} in libvirt"  user_in_group "$TARGET_USER" libvirt
    check "/dev/kvm present"                test -e /dev/kvm
    soft_check "libvirt QEMU daemon active (virtqemud.socket/service)" \
        bash -c 'systemctl is-active --quiet virtqemud.socket || systemctl is-active --quiet virtqemud.service'

    step "System tools (soft checks)"
    soft_check "nmap"                       command -v nmap
    soft_check "lm_sensors (sensors)"       command -v sensors
    soft_check "SELinux troubleshoot"       rpm -q setroubleshoot-server

    step "Security / pentesting (soft checks, opt-in Stage 08)"
    soft_check "optional: web tools (ffuf, nuclei, subfinder)" \
        cmds_present ffuf nuclei subfinder
    soft_check "optional: network tools (tshark, sslscan, testssl, proxychains4)" \
        cmds_present tshark sslscan testssl proxychains4
    soft_check "optional: external web tools (sqlmap, feroxbuster, dalfox, arjun)" \
        user_cmds_present "$target_bin" sqlmap feroxbuster dalfox arjun
    soft_check "optional: external recon tools (httpx, naabu, katana, tlsx, gau, gf)" \
        user_cmds_present "$target_bin" httpx naabu katana tlsx gau gf
    soft_check "optional: external support tools (trufflehog, interactsh-client, mitmproxy, jwt_tool)" \
        user_cmds_present "$target_bin" trufflehog interactsh-client mitmproxy jwt_tool
    soft_check "optional: Burp Suite (unified Pro/Community, user-local)" \
        user_cmds_present "$target_bin" burpsuite
    soft_check "optional: Burp Suite bundled JRE" \
        test -x "$target_home/.local/opt/burpsuite/jre/bin/java"
    soft_check "optional: Caido Desktop + CLI (user-local)" \
        user_cmds_present "$target_bin" caido caido-cli
    soft_check "optional: Caido Desktop app binary" \
        test -x "$target_home/.local/opt/caido-desktop/caido"
    soft_check "optional: user in wireshark group" user_in_group "$TARGET_USER" wireshark
    soft_check "optional: pinned SecLists wordlists" \
        seclists_verified "$target_home"
    soft_check "optional: pinned Assetnote wordlists" \
        assetnote_wordlists_verified "$target_home"
    soft_check "optional: pinned gf patterns" \
        gf_patterns_verified "$target_home"
    soft_check "optional: pinned nuclei templates" \
        nuclei_templates_verified "$target_home"
    soft_check "optional: pinned nuclei wrapper" \
        nuclei_wrapper_verified "$target_home"

    step "GNOME appearance (soft checks, opt-in Stage 09)"
    soft_check "Dash to Dock extension"     rpm -q gnome-shell-extension-dash-to-dock
    soft_check "Blur my Shell extension"    rpm -q gnome-shell-extension-blur-my-shell
    soft_check "Papirus-Dark icons"         rpm -q papirus-icon-theme-dark
    soft_check "Bibata cursor theme"        test -f "$target_home/.local/share/icons/Bibata-Modern-Classic/index.theme"
    soft_check "Custom wallpaper"           test -f "$target_home/.config/background"
    soft_check "GNOME custom shortcuts registered" \
        gnome_custom_shortcuts_registered
    soft_check "GNOME custom shortcuts avoid reserved/conflicting chords" \
        gnome_custom_shortcuts_no_conflicts
    soft_check "GNOME shortcut: Terminal (Super+Return)" \
        gnome_custom_shortcut_ok terminal "<Super>Return" \
            "$target_home/.local/kitty.app/bin/kitty"
    soft_check "GNOME shortcut: Project Terminal (Super+Alt+T)" \
        gnome_custom_shortcut_ok project_terminal "<Super><Alt>t" \
            "$target_home/.local/kitty.app/bin/kitty --directory $target_home/Projects/offensive-box-setup"
    soft_check "run-or-raise extension installed" \
        run_or_raise_extension_installed
    soft_check "run-or-raise extension enabled" \
        shell_extension_enabled "run-or-raise@edvard.cz"
    soft_check "run-or-raise focus shortcuts configured" \
        run_or_raise_shortcuts_configured
    soft_check "run-or-raise shortcuts avoid reserved/conflicting chords" \
        run_or_raise_shortcuts_no_conflicts
    soft_check "GNOME search providers trimmed and ordered" \
        search_providers_configured
    soft_check "Quick Settings Super+S binding cleared" \
        quick_settings_super_s_cleared
    soft_check "Fuzzy Application Search extension installed" \
        extension_installed "fuzzy-application-search@mkhl.codeberg.page" \
        scoring.js
    soft_check "Fuzzy Application Search extension enabled" \
        shell_extension_enabled "fuzzy-application-search@mkhl.codeberg.page"
    soft_check "Launchpad Search extension installed" \
        extension_with_schemas_installed "launchpad-search@mateusseiboth.github.io" \
        schemas/org.gnome.shell.extensions.launchpad-search.gschema.xml
    soft_check "Launchpad Search extension enabled" \
        shell_extension_enabled "launchpad-search@mateusseiboth.github.io"
    soft_check "Launchpad Search shortcut is Super+S" \
        launchpad_search_shortcut_configured
    soft_check "Dynamic Music Pill extension installed" \
        extension_with_schemas_installed "dynamic-music-pill@andbal" \
        schemas/org.gnome.shell.extensions.dynamic-music-pill.gschema.xml
    soft_check "Dynamic Music Pill extension enabled" \
        shell_extension_enabled "dynamic-music-pill@andbal"
    soft_check "Dynamic Music Pill calm settings configured" \
        dynamic_music_pill_settings_configured
    soft_check "Quick Settings Audio Panel widget order saved (if installed)" \
        quick_settings_audio_panel_order_configured

    step "Services / power"
    local svc
    for svc in firewalld tuned tuned-ppd irqbalance mcelog smartd fstrim.timer btrfs-scrub.timer; do
        check "service active: ${svc}"      systemctl is-active "$svc"
    done
    soft_check "chronyd active"             systemctl is-active chronyd
    soft_check "zram swap active"           bash -c 'swapon --show 2>/dev/null | grep -q zram'

    step "Memory protection / swap fallback"
    check "uresourced config: Global MaxMemoryLow=${MEMORY_LOW}" \
        test "$(ini_get "$URESOURCED_CONF" Global MaxMemoryLow)" = "$MEMORY_LOW"
    check "uresourced config: ActiveUser MemoryLow=${MEMORY_LOW}" \
        test "$(ini_get "$URESOURCED_CONF" ActiveUser MemoryLow)" = "$MEMORY_LOW"
    soft_check "uresourced active" systemctl is-active --quiet uresourced
    soft_check "uresourced session.slice MemoryLow=${MEMORY_LOW} live (relogin if pending)" \
        uresourced_session_low_is_1g
    check "Btrfs swapfile ${SWAPFILE} (${SWAP_SIZE}, mode 600)" \
        swapfile_exists_8g_mode600
    if [[ $EUID -eq 0 ]]; then
        soft_check "Btrfs swapfile layout valid (NOCOW/swap-compatible)" \
            btrfs_swapfile_valid
    else
        info "  Btrfs swapfile layout check requires root — skipped (run with sudo)."
    fi
    check "fstab entry for ${SWAPFILE} (pri=${SWAP_PRIORITY})" fstab_swapfile_prio10
    check "swapfile active at priority ${SWAP_PRIORITY}" swapfile_active_prio10
    soft_check "systemd-oomd active, earlyoom not installed" systemd_oomd_kept
    info "  swap devices: $(swapon --show=NAME,SIZE,PRIO --noheadings 2>/dev/null | awk '{printf "%s%s (%s, pri %s)", sep, $1, $2, $3; sep=", "}')"
    info "  vm.swappiness=$(sysctl -n vm.swappiness 2>/dev/null || echo '?') (intentionally unchanged by Stage 12)"

    echo
    banner "RESULT: PASS=${PASS}  FAIL=${FAIL}  WARN=${WARN_N}"
    info "Log: $CURRENT_LOG"
    if (( FAIL == 0 )); then
        ok "Everything checks out. Enjoy Fedora 45 GNOME!"
    else
        err "${FAIL} check(s) failed — see the lines marked ✗ above."
        exit 1
    fi
}

main "$@"
