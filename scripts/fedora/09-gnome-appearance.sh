#!/usr/bin/env bash
# =============================================================================
#  09-gnome-appearance.sh (GNOME edition, opt-in)
#  Applies the workstation GNOME appearance captured from the live desktop:
#    - GNOME Shell extensions (Dash to Dock, Blur my Shell, AppIndicator,
#      run-or-raise, Fuzzy Application Search, Launchpad Search,
#      Dynamic Music Pill)
#    - Dash to Dock settings, Blur my Shell popup setting, favorite apps
#    - GNOME search provider trim/order, Launchpad Super+S (clears the Quick
#      Settings Super+S binding), Dynamic Music Pill calm settings and
#      Quick Settings Audio Panel widget order (when installed)
#    - Repo-managed custom shortcuts (terminal + run-or-raise focus shortcuts;
#      preserves existing user shortcuts)
#    - Dark style, purple accent, Adwaita, Papirus-Dark icons and Bibata cursor
#    - Inter/JetBrains Mono fonts, clock without seconds, Night Light (3500 K)
#    - Custom wallpaper (dotfiles/background.jpg)
#
#  Usage: sudo ./scripts/fedora/09-gnome-appearance.sh [--dry-run]
# =============================================================================
set -euo pipefail

DRY_RUN=0

usage() {
    cat <<EOF
Usage: sudo $0 [--dry-run]
  --dry-run   Show what would be done without changing the system.
  -h, --help  Show this help.

Applies the saved GNOME desktop look for the invoking user (SUDO_USER):
  - installs extension/theme RPMs from manifests/fedora-user-apps.ini [gnome-appearance]
  - installs Bibata-Modern-Classic cursor theme (pinned v${BIBATA_VERSION:-2.0.6})
  - installs pinned run-or-raise v${RUN_OR_RAISE_VERSION:-49} extension + focus shortcuts
  - installs pinned EGO extensions: Dynamic Music Pill v71,
    Fuzzy Application Search v3, Launchpad Search v1.4.1
  - trims/orders native GNOME search providers, sets Launchpad to Super+S,
    clears the Quick Settings Super+S binding, saves calm Dynamic Music Pill
    settings, and saves Quick Settings Audio Panel widget order if installed
  - installs dotfiles/background.jpg as ~/.config/background
  - restores dock, blur, favorites, typography, clock, Night Light, accent,
    icons, cursor and wallpaper settings
  - installs repo-managed GNOME custom shortcuts (Terminal, Project
    Terminal) without removing user shortcuts
EOF
}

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
BIBATA_VERSION="2.0.6"
BIBATA_URL="https://github.com/ful1e5/Bibata_Cursor/releases/download/v${BIBATA_VERSION}/Bibata-Modern-Classic.tar.xz"
BIBATA_SHA256="4cfe5256374d7a465e05d6590dbc10745dc9d362bf955eaa2ac79b4070b0f3aa"
RUN_OR_RAISE_VERSION="49"
RUN_OR_RAISE_UUID="run-or-raise@edvard.cz"
RUN_OR_RAISE_URL="https://github.com/CZ-NIC/run-or-raise/archive/refs/tags/v${RUN_OR_RAISE_VERSION}.tar.gz"
RUN_OR_RAISE_SHA256="53c622887eaba38ef6b1a8f162aa61732b8a064f76dd8219d05443ddad0ee5df"
DYNAMIC_MUSIC_PILL_UUID="dynamic-music-pill@andbal"
DYNAMIC_MUSIC_PILL_VERSION="71"
DYNAMIC_MUSIC_PILL_TAG="78677"
DYNAMIC_MUSIC_PILL_SHA256="40e29998c99d5ca7d6a507f4a9ee1763593618c79956bd0c8c738199bb1be1ef"
FUZZY_APPLICATION_SEARCH_UUID="fuzzy-application-search@mkhl.codeberg.page"
FUZZY_APPLICATION_SEARCH_VERSION="3"
FUZZY_APPLICATION_SEARCH_TAG="78247"
FUZZY_APPLICATION_SEARCH_SHA256="54d20c9e330f176e4496102624f6b38d2d31184a5ff9fd87f07f98117bb885a6"
LAUNCHPAD_SEARCH_UUID="launchpad-search@mateusseiboth.github.io"
LAUNCHPAD_SEARCH_VERSION="1.4.1"
LAUNCHPAD_SEARCH_TAG="79632"
LAUNCHPAD_SEARCH_SHA256="6daa237db824831eb8547ba6b298ea4f964ecc0d76202322101642e2762fd191"
QUICK_SETTINGS_AUDIO_PANEL_UUID="quick-settings-audio-panel@rayzeq.github.io"
BACKGROUND_ASSET="$ROOT_DIR/dotfiles/background.jpg"

install_bibata() {
    local cursor_dir="$TARGET_HOME/.local/share/icons/Bibata-Modern-Classic"
    local stamp="$cursor_dir/.bibata-pin"
    local pin="${BIBATA_VERSION}|${BIBATA_SHA256}"

    [[ -L $cursor_dir ]] && die "Refusing symlinked cursor directory: $cursor_dir"
    [[ ! -e $cursor_dir || -d $cursor_dir ]] \
        || die "Cursor path exists and is not a directory: $cursor_dir"
    if [[ -f $cursor_dir/index.theme && ! -L $cursor_dir/index.theme ]] \
        && stamp_matches "$stamp" "$pin"; then
        info "Bibata-Modern-Classic v${BIBATA_VERSION} already installed."
        return 0
    fi
    if (( DRY_RUN )); then
        info "[dry-run] would download Bibata-Modern-Classic v${BIBATA_VERSION}, verify sha256, and extract to $cursor_dir"
        _log_write "DRYRUN install Bibata v${BIBATA_VERSION} -> ${cursor_dir}"
        return 0
    fi

    local dl_dir="$TARGET_HOME/.cache/gnome-appearance-dl"
    local archive="$dl_dir/Bibata-Modern-Classic.tar.xz"
    local tmp="$dl_dir/extract"

    ensure_owned_dir "$dl_dir" "$TARGET_HOME/.local/share/icons"
    require_network
    info "Downloading Bibata-Modern-Classic v${BIBATA_VERSION}..."
    ensure_downloaded_verified "$BIBATA_URL" "$BIBATA_SHA256" "$archive" \
        "Bibata-Modern-Classic v${BIBATA_VERSION}"
    assert_safe_archive "$archive" tar
    run_as_user rm -rf "$tmp"
    ensure_owned_dir "$tmp"
    run_as_user tar -xJf "$archive" -C "$tmp"
    [[ -d $tmp/Bibata-Modern-Classic && ! -L $tmp/Bibata-Modern-Classic ]] \
        || die "Bibata archive did not contain Bibata-Modern-Classic/"
    run_as_user rm -rf "$cursor_dir"
    run_as_user mv "$tmp/Bibata-Modern-Classic" "$cursor_dir"
    write_stamp "$stamp" "$pin"
    run_as_user rm -rf "$tmp" "$archive"
    ok "Installed Bibata-Modern-Classic v${BIBATA_VERSION} to $cursor_dir"
}

install_run_or_raise() {
    local ext_dir="$TARGET_HOME/.local/share/gnome-shell/extensions/$RUN_OR_RAISE_UUID"
    local stamp="$ext_dir/.run-or-raise-pin"
    local pin="${RUN_OR_RAISE_VERSION}|${RUN_OR_RAISE_SHA256}"

    [[ -L $ext_dir ]] && die "Refusing symlinked extension directory: $ext_dir"
    [[ ! -e $ext_dir || -d $ext_dir ]] \
        || die "Extension path exists and is not a directory: $ext_dir"
    if [[ -f $ext_dir/metadata.json && ! -L $ext_dir/metadata.json ]] \
        && stamp_matches "$stamp" "$pin"; then
        info "run-or-raise v${RUN_OR_RAISE_VERSION} already installed."
        return 0
    fi
    if (( DRY_RUN )); then
        info "[dry-run] would download run-or-raise v${RUN_OR_RAISE_VERSION}, verify sha256, and install to $ext_dir"
        _log_write "DRYRUN install run-or-raise v${RUN_OR_RAISE_VERSION} -> ${ext_dir}"
        return 0
    fi

    local dl_dir="$TARGET_HOME/.cache/gnome-appearance-dl"
    local archive="$dl_dir/run-or-raise-v${RUN_OR_RAISE_VERSION}.tar.gz"
    local tmp="$dl_dir/extract-run-or-raise"
    local src="$tmp/run-or-raise-${RUN_OR_RAISE_VERSION}"

    ensure_owned_dir "$dl_dir" "$TARGET_HOME/.local/share/gnome-shell/extensions"
    require_network
    info "Downloading run-or-raise v${RUN_OR_RAISE_VERSION}..."
    ensure_downloaded_verified "$RUN_OR_RAISE_URL" "$RUN_OR_RAISE_SHA256" \
        "$archive" "run-or-raise v${RUN_OR_RAISE_VERSION}"
    assert_safe_archive "$archive" tar
    run_as_user rm -rf "$tmp"
    ensure_owned_dir "$tmp"
    run_as_user tar -xzf "$archive" -C "$tmp"
    [[ -f $src/metadata.json && -f $src/extension.js && -f $src/prefs.js \
        && -f $src/convenience.js && -d $src/lib && -d $src/schemas ]] \
        || die "run-or-raise archive layout was not as expected"
    run_as_user rm -rf "$ext_dir"
    ensure_owned_dir "$ext_dir"
    run_as_user cp -a \
        "$src/metadata.json" "$src/extension.js" "$src/prefs.js" \
        "$src/convenience.js" "$src/lib" "$src/schemas" \
        "$src/shortcuts.default" "$src/LICENSE" "$ext_dir/"
    run_as_user glib-compile-schemas "$ext_dir/schemas"
    write_stamp "$stamp" "$pin"
    run_as_user rm -rf "$tmp" "$archive"
    ok "Installed run-or-raise v${RUN_OR_RAISE_VERSION} to $ext_dir"
}

install_ego_extension() {
    # install_ego_extension <uuid> <label> <version-tag> <sha256> [required-path...]
    # Pins an extensions.gnome.org ZIP by version tag + SHA-256, verifies the
    # archive metadata UUID, extracts into the user extension directory, and
    # compiles any bundled GSettings schemas.
    local uuid=$1 label=$2 version_tag=$3 sha=$4
    shift 4
    local -a required=("$@")
    local ext_dir="$TARGET_HOME/.local/share/gnome-shell/extensions/$uuid"
    local stamp="$ext_dir/.ego-pin"
    local pin="${version_tag}|${sha}"
    local url="https://extensions.gnome.org/download-extension/${uuid}.shell-extension.zip?version_tag=${version_tag}"
    local dl_dir="$TARGET_HOME/.cache/gnome-appearance-dl"
    local archive="$dl_dir/${uuid}-${version_tag}.zip"
    local tmp="$dl_dir/extract-${uuid}"
    local path ready=0

    [[ -L $ext_dir ]] && die "Refusing symlinked extension directory: $ext_dir"
    [[ ! -e $ext_dir || -d $ext_dir ]] \
        || die "Extension path exists and is not a directory: $ext_dir"
    if [[ -f $ext_dir/metadata.json && -f $ext_dir/extension.js ]] \
        && stamp_matches "$stamp" "$pin"; then
        ready=1
        for path in "${required[@]}"; do
            [[ -e "$ext_dir/$path" ]] || { ready=0; break; }
        done
        if (( ready )) && [[ -d $ext_dir/schemas \
            && ! -f $ext_dir/schemas/gschemas.compiled ]]; then
            ready=0
        fi
    fi
    if (( ready )); then
        info "${label} already installed (EGO tag ${version_tag})."
        return 0
    fi
    if (( DRY_RUN )); then
        info "[dry-run] would download ${label} (EGO tag ${version_tag}), verify sha256, and install to $ext_dir"
        _log_write "DRYRUN install ${label} EGO tag ${version_tag} -> ${ext_dir}"
        return 0
    fi

    ensure_owned_dir "$dl_dir" "$TARGET_HOME/.local/share/gnome-shell/extensions"
    require_network
    info "Downloading ${label} (EGO tag ${version_tag})..."
    ensure_downloaded_verified "$url" "$sha" "$archive" \
        "${label} (EGO tag ${version_tag})"
    assert_safe_archive "$archive" zip
    run_as_user rm -rf "$tmp"
    ensure_owned_dir "$tmp"
    run_as_user unzip -q "$archive" -d "$tmp"
    [[ -f $tmp/metadata.json && -f $tmp/extension.js ]] \
        || die "${label} archive layout was not as expected"
    for path in "${required[@]}"; do
        [[ -e "$tmp/$path" ]] \
            || die "${label} archive missing expected path: $path"
    done
    python3 - "$tmp/metadata.json" "$uuid" <<'PY' || die "${label} archive UUID mismatch"
import json
import sys

with open(sys.argv[1], encoding="utf-8") as metadata_file:
    metadata = json.load(metadata_file)
if metadata.get("uuid") != sys.argv[2]:
    raise SystemExit(1)
PY
    run_as_user rm -rf "$ext_dir"
    ensure_owned_dir "$ext_dir"
    run_as_user cp -a "$tmp/." "$ext_dir/"
    if [[ -d $ext_dir/schemas ]]; then
        run_as_user glib-compile-schemas "$ext_dir/schemas"
    fi
    write_stamp "$stamp" "$pin"
    run_as_user rm -rf "$tmp" "$archive"
    ok "Installed ${label} (EGO tag ${version_tag}) to $ext_dir"
}

install_background() {
    local dst="$TARGET_HOME/.config/background"
    install_user_file "$BACKGROUND_ASSET" "$dst" 0644 0 "wallpaper $dst"
}

main() {
    stage_init "GNOME Stage 09 — appearance (dock / theme)"
    detect_target_user

    local enabled_exts disabled_exts favorite_apps bg_uri
    local launchpad_schema_dir dynamic_music_pill_schema_dir audio_panel_schema_dir
    enabled_exts="['background-logo@fedorahosted.org', 'dash-to-dock@micxgx.gmail.com',"
    enabled_exts+=" 'apps-menu@gnome-shell-extensions.gcampax.github.com',"
    enabled_exts+=" 'places-menu@gnome-shell-extensions.gcampax.github.com',"
    enabled_exts+=" 'launch-new-instance@gnome-shell-extensions.gcampax.github.com',"
    enabled_exts+=" 'appindicatorsupport@rgcjonas.gmail.com', 'blur-my-shell@aunetx',"
    enabled_exts+=" 'GPaste@gnome-shell-extensions.gnome.org',"
    enabled_exts+=" '${RUN_OR_RAISE_UUID}',"
    enabled_exts+=" '${DYNAMIC_MUSIC_PILL_UUID}',"
    enabled_exts+=" '${FUZZY_APPLICATION_SEARCH_UUID}',"
    enabled_exts+=" '${LAUNCHPAD_SEARCH_UUID}']"
    disabled_exts="['window-list@gnome-shell-extensions.gcampax.github.com']"

    favorite_apps="['com.obsproject.Studio.desktop', 'org.gnome.Nautilus.desktop',"
    favorite_apps+=" 'com.ticktick.TickTick.desktop', 'org.telegram.desktop.desktop', 'discord.desktop',"
    favorite_apps+=" 'com.spotify.Client.desktop', 'com.notion.app.desktop.notion.desktop',"
    favorite_apps+=" 'net.xmind.XMind.desktop', 'md.obsidian.Obsidian.desktop',"
    favorite_apps+=" 'com.microsoft.VSCode.desktop',"
    favorite_apps+=" 'com.termius.Termius.desktop', 'org.gnome.Ptyxis.desktop',"
    favorite_apps+=" 'install4j_1m3xy4z-BurpSuite.desktop', 'org.mozilla.firefox.desktop',"
    favorite_apps+=" 'com.brave.Browser.desktop']"

    banner "GNOME appearance — dock, blur, theme, wallpaper"

    step "Extension and theme packages"
    install_pkg_section "$SYS_APPS_FILE" gnome-appearance --no-weak-deps

    step "Cursor theme (Bibata-Modern-Classic)"
    install_bibata

    step "Focus-or-launch extension (run-or-raise)"
    install_run_or_raise

    step "Pinned GNOME search and media extensions"
    install_ego_extension "$DYNAMIC_MUSIC_PILL_UUID" \
        "Dynamic Music Pill v${DYNAMIC_MUSIC_PILL_VERSION}" \
        "$DYNAMIC_MUSIC_PILL_TAG" "$DYNAMIC_MUSIC_PILL_SHA256" \
        "schemas/org.gnome.shell.extensions.dynamic-music-pill.gschema.xml"
    install_ego_extension "$FUZZY_APPLICATION_SEARCH_UUID" \
        "Fuzzy Application Search v${FUZZY_APPLICATION_SEARCH_VERSION}" \
        "$FUZZY_APPLICATION_SEARCH_TAG" "$FUZZY_APPLICATION_SEARCH_SHA256" \
        "scoring.js"
    install_ego_extension "$LAUNCHPAD_SEARCH_UUID" \
        "Launchpad Search v${LAUNCHPAD_SEARCH_VERSION}" \
        "$LAUNCHPAD_SEARCH_TAG" "$LAUNCHPAD_SEARCH_SHA256" \
        "schemas/org.gnome.shell.extensions.launchpad-search.gschema.xml"

    step "GNOME Shell extensions"
    gnome_merge_extension_lists "$enabled_exts" "$disabled_exts"

    step "Custom keyboard shortcuts"
    # Commands use absolute paths: GNOME shortcuts run with the session PATH
    # (/usr/local/bin:/usr/bin), not an interactive zsh alias/PATH environment.
    gnome_apply_custom_keybindings \
        terminal "Terminal" \
            "$TARGET_HOME/.local/kitty.app/bin/kitty" "<Super>Return" \
        project_terminal "Project Terminal" \
            "$TARGET_HOME/.local/kitty.app/bin/kitty --directory $TARGET_HOME/Projects/offensive-box-setup" \
            "<Super><Alt>t"

    step "Focus-or-launch shortcuts (run-or-raise)"
    # Focus-or-launch shortcuts for pinned apps outside the dock's Super+1..0 slots.
    gnome_apply_run_or_raise_shortcuts \
        "$TARGET_HOME/.config/run-or-raise/shortcuts.conf" \
        "<Super>b,$TARGET_HOME/.local/opt/burpsuite/BurpSuite,install4j-burp-StartBurp," \
        "<Super><Shift>t,$TARGET_HOME/.local/bin/t3code-desktop,com.t3tools.T3Code," \
        "<Super><Shift>a,$TARGET_HOME/.local/opt/antigravity/antigravity-app,antigravity-app," \
        "<Super><Shift>i,/opt/antigravity-ide/antigravity-ide,Antigravity,"

    step "GNOME search providers"
    gnome_apply_settings \
        org.gnome.desktop.search-providers disabled "['org.gnome.Boxes.desktop', 'org.gnome.seahorse.Application.desktop', 'org.gnome.Software.desktop', 'org.gnome.Calendar.desktop', 'org.mozilla.firefox.desktop', 'org.gnome.clocks.desktop', 'org.gnome.Characters.desktop']" \
        org.gnome.desktop.search-providers enabled "@as []" \
        org.gnome.desktop.search-providers sort-order "['org.gnome.Calculator.desktop', 'org.gnome.Nautilus.desktop', 'org.gnome.Settings.desktop', 'org.gnome.GPaste.Ui.desktop', 'org.gnome.Contacts.desktop']"

    step "Launcher, media pill and Quick Settings bindings"
    launchpad_schema_dir="$TARGET_HOME/.local/share/gnome-shell/extensions/$LAUNCHPAD_SEARCH_UUID/schemas"
    dynamic_music_pill_schema_dir="$TARGET_HOME/.local/share/gnome-shell/extensions/$DYNAMIC_MUSIC_PILL_UUID/schemas"
    audio_panel_schema_dir="$TARGET_HOME/.local/share/gnome-shell/extensions/$QUICK_SETTINGS_AUDIO_PANEL_UUID/schemas"

    gnome_apply_settings \
        org.gnome.shell.keybindings toggle-quick-settings "@as []"

    gnome_apply_settings_schemadir "$launchpad_schema_dir" \
        org.gnome.shell.extensions.launchpad-search toggle-launcher "['<Super>s']"

    gnome_apply_settings_schemadir "$dynamic_music_pill_schema_dir" \
        org.gnome.shell.extensions.dynamic-music-pill enable-lyrics true \
        org.gnome.shell.extensions.dynamic-music-pill lyric-fade-enable false \
        org.gnome.shell.extensions.dynamic-music-pill panel-pill-width 250 \
        org.gnome.shell.extensions.dynamic-music-pill pill-dynamic-width false \
        org.gnome.shell.extensions.dynamic-music-pill pill-enable-word-level false \
        org.gnome.shell.extensions.dynamic-music-pill pill-width 250 \
        org.gnome.shell.extensions.dynamic-music-pill position-mode 1 \
        org.gnome.shell.extensions.dynamic-music-pill scroll-text false \
        org.gnome.shell.extensions.dynamic-music-pill target-container 2

    if [[ -f $audio_panel_schema_dir/gschemas.compiled ]]; then
        gnome_apply_settings_schemadir "$audio_panel_schema_dir" \
            org.gnome.shell.extensions.quick-settings-audio-panel widgets-order "['profile-switcher', 'output-volume-slider', 'perdevice-volume-sliders', 'balance-slider', 'input-volume-slider', 'applications-volume-sliders', 'mpris-controllers']"
    else
        info "Quick Settings Audio Panel extension not installed; skipping optional widget-order setting."
    fi

    step "Dash to Dock + favorite apps"
    gnome_apply_settings \
        org.gnome.shell.extensions.dash-to-dock apply-custom-theme true \
        org.gnome.shell.extensions.dash-to-dock autohide true \
        org.gnome.shell.extensions.dash-to-dock autohide-in-fullscreen true \
        org.gnome.shell.extensions.dash-to-dock background-opacity 0.8 \
        org.gnome.shell.extensions.dash-to-dock custom-theme-shrink false \
        org.gnome.shell.extensions.dash-to-dock dash-max-icon-size 44 \
        org.gnome.shell.extensions.dash-to-dock dock-fixed false \
        org.gnome.shell.extensions.dash-to-dock dock-position "'BOTTOM'" \
        org.gnome.shell.extensions.dash-to-dock height-fraction 0.9 \
        org.gnome.shell.extensions.dash-to-dock hide-tooltip false \
        org.gnome.shell.extensions.dash-to-dock intellihide true \
        org.gnome.shell.extensions.dash-to-dock intellihide-mode "'ALL_WINDOWS'" \
        org.gnome.shell.extensions.dash-to-dock middle-click-action "'launch'" \
        org.gnome.shell.extensions.dash-to-dock preferred-monitor -2 \
        org.gnome.shell.extensions.dash-to-dock preferred-monitor-by-connector "'HDMI-1'" \
        org.gnome.shell.extensions.dash-to-dock scroll-action "'cycle-windows'" \
        org.gnome.shell.extensions.dash-to-dock shift-click-action "'minimize'" \
        org.gnome.shell.extensions.dash-to-dock shift-middle-click-action "'launch'" \
        org.gnome.shell.extensions.dash-to-dock show-apps-at-top true \
        org.gnome.shell.extensions.dash-to-dock show-mounts false \
        org.gnome.shell.extensions.dash-to-dock show-trash false \
        org.gnome.shell favorite-apps "$favorite_apps"

    step "Blur my Shell"
    gnome_apply_settings \
        org.gnome.shell.extensions.blur-my-shell.popup screenshot-corner-radius 36

    step "Theme, icons and accent"
    gnome_apply_settings \
        org.gnome.desktop.interface color-scheme "'prefer-dark'" \
        org.gnome.desktop.interface gtk-theme "'Adwaita'" \
        org.gnome.desktop.interface accent-color "'purple'" \
        org.gnome.desktop.interface icon-theme "'Papirus-Dark'" \
        org.gnome.desktop.interface cursor-theme "'Bibata-Modern-Classic'" \
        org.gnome.desktop.wm.preferences theme "'Adwaita'" \
        org.gnome.desktop.wm.preferences button-layout "'appmenu:minimize,close'"

    step "Typography, clock and Night Light"
    gnome_apply_settings \
        org.gnome.desktop.interface clock-show-seconds false \
        org.gnome.desktop.interface font-name "'Inter 11'" \
        org.gnome.desktop.interface document-font-name "'Inter 12'" \
        org.gnome.desktop.interface monospace-font-name "'JetBrains Mono 11'" \
        org.gnome.settings-daemon.plugins.color night-light-schedule-automatic true \
        org.gnome.settings-daemon.plugins.color night-light-schedule-from 20.0 \
        org.gnome.settings-daemon.plugins.color night-light-schedule-to 6.0 \
        org.gnome.settings-daemon.plugins.color night-light-temperature 3500 \
        org.gnome.settings-daemon.plugins.color night-light-enabled true

    step "Wallpaper"
    install_background
    bg_uri="file://${TARGET_HOME}/.config/background"
    gnome_apply_settings \
        org.gnome.desktop.background picture-uri "'${bg_uri}'" \
        org.gnome.desktop.background picture-uri-dark "'${bg_uri}'" \
        org.gnome.desktop.background picture-options "'zoom'"

    stage_done "Stage 09 complete — GNOME appearance"
    info "Log out and back in to reload GNOME Shell extensions/theme on Wayland."
    info "GNOME shortcuts guide: docs/gnome-shortcuts.md"
}

main "$@"
