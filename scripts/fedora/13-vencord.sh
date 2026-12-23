#!/usr/bin/env bash
# =============================================================================
#  13-vencord.sh  (GNOME edition, opt-in)
#  Installs the official Vencord Installer CLI for the invoking user, patches
#  the Discord RPM with Vencord, and applies the curated plugin preset.
#
#  Usage: sudo ./scripts/fedora/13-vencord.sh [--no-plugins] [--repair] [--dry-run]
#
#  Notes:
#   - Vencord Installer CLI is pinned to v1.6.1 (sha256-verified below;
#     override with VENCORD_INSTALLER_VERSION / VENCORD_INSTALLER_SHA256).
#   - Trust boundary: the pinned installer CLI still downloads the latest
#     Vencord devbuild at install time (upstream installer behavior; not
#     reproducibly hash-locked). Re-run only when you accept that update.
#   - Close Discord before running. Re-run after Discord updates (the new
#     app-*/resources/app.asar is unpatched until this script runs again).
#   - Vencord is a client mod and technically violates Discord's Terms of
#     Service; use at your own risk.
# =============================================================================
set -euo pipefail

DRY_RUN=0
WITH_PLUGINS=1
FORCE_REPAIR=0
VENCORD_INSTALLER_VERSION="${VENCORD_INSTALLER_VERSION:-1.6.1}"
VENCORD_INSTALLER_SHA256="${VENCORD_INSTALLER_SHA256:-0f0946f167c67753431aed0436d7935bab3f76a2e5d8ccfe50deb208f9d85409}"
VENCORD_BRANCH="${VENCORD_BRANCH:-stable}"

# Curated Vencord plugin preset (user-facing plugins only; core/API plugins
# are enabled automatically by Vencord).
VENCORD_PLUGINS=(
    # Privacy / security / monitoring
    ClearURLs
    BetterSessions
    MessageLogger
    RelationshipNotifier
    SilentTyping
    SilentMessageToggle
    ViewRaw
    ConsoleJanitor
    # Chat / messaging
    NoReplyMention
    NoMaskedUrlPaste
    Unindent
    UnsuppressEmbeds
    RevealAllSpoilers
    QuickReply
    ValidReply
    ValidUser
    Translate
    TypingIndicator
    ShikiCodeblocks
    # Media / files / images
    ImageZoom
    ImageFilename
    FixImagesQuality
    ViewIcons
    ReverseImageSearch
    CopyFileContents
    DirectFileDownload
    BetterUploadButton
    # Emoji / GIF / stickers
    GifPaste
    StickerPaste
    FavoriteEmojiFirst
    # Navigation / organization
    PinDMs
    KeepCurrentChannel
    JumpToTop
    NoF1
    NoMiddleClickPaste
    # Server / roles
    ServerInfo
    MemberCount
    PermissionsViewer
    # Voice / Spotify
    SpotifyControls
    NotificationVolume
)

usage() {
    cat <<EOF
Usage: sudo $0 [--no-plugins] [--repair] [--dry-run]
  Installs the pinned Vencord Installer CLI to ~/.local/bin/vencord-installer,
  patches the Discord stable RPM install with the latest Vencord build, and
  enables the curated ${#VENCORD_PLUGINS[@]}-plugin preset in
  ~/.config/Vencord/settings/settings.json (existing settings are preserved).
  --no-plugins  Install/patch Vencord only; leave plugin settings untouched.
  --repair      Force a re-patch/download even if Vencord is already patched.
  --dry-run     Show what would be done without changing the system.
  -h, --help    Show this help.

Close Discord before running. Re-run this script after a Discord update.
EOF
}

while (($#)); do
    case $1 in
        --no-plugins) WITH_PLUGINS=0 ;;
        --repair)     FORCE_REPAIR=1 ;;
        --dry-run)    DRY_RUN=1 ;;
        -h|--help)    usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
    shift
done

# shellcheck source=../../lib/fedora/common.sh
source "$(dirname "$(readlink -f "$0")")/../../lib/fedora/common.sh"

installer_hash_ok() {
    local file=$1
    [[ -x $file && ! -L $file && -n $VENCORD_INSTALLER_SHA256 ]] || return 1
    sha256_matches "$file" "$VENCORD_INSTALLER_SHA256"
}

discord_running() {
    pgrep -u "$TARGET_USER" -f \
        '(^|/)(discord/app-[^/]+/Discord|Discord|discord)([[:space:]]|$)' \
        >/dev/null 2>&1
}

plugins_preset_applied() {
    local settings="$TARGET_HOME/.config/Vencord/settings/settings.json"
    [[ -f $settings && ! -L $settings ]] || return 1
    python3 -c '
import json, sys
path, wanted = sys.argv[1], sys.argv[2:]
try:
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
except Exception:
    sys.exit(1)
plugins = data.get("plugins", {}) if isinstance(data, dict) else {}
for name in wanted:
    entry = plugins.get(name)
    if not isinstance(entry, dict) or not entry.get("enabled"):
        sys.exit(1)
' "$settings" "${VENCORD_PLUGINS[@]}" 2>/dev/null
}

apply_plugin_preset() {
    local settings="$TARGET_HOME/.config/Vencord/settings/settings.json"
    local json ts
    [[ -L $settings ]] && die "Refusing symlinked Vencord settings file: $settings"
    [[ ! -e $settings || -f $settings ]] \
        || die "Vencord settings path exists and is not a regular file: $settings"
    ensure_owned_dir "$(dirname "$settings")"
    if [[ -f $settings ]]; then
        ts=$(date +%Y%m%d-%H%M%S)
        backup_user_file "$settings" ".bak-13-vencord-${ts}"
    fi
    if ! json=$(run_as_user_capture python3 -c '
import json, os, sys

path, wanted = sys.argv[1], sys.argv[2:]
data = {}
if os.path.exists(path):
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
if not isinstance(data, dict):
    raise SystemExit("invalid Vencord settings JSON: " + path)
plugins = data.setdefault("plugins", {})
if not isinstance(plugins, dict):
    raise SystemExit("invalid Vencord plugins settings: " + path)
for name in wanted:
    entry = plugins.get(name)
    if not isinstance(entry, dict):
        entry = {}
    entry["enabled"] = True
    plugins[name] = entry
json.dump(data, sys.stdout, indent=4)
sys.stdout.write("\n")
' "$settings" "${VENCORD_PLUGINS[@]}"); then
        die "Failed to update Vencord plugin settings: $settings"
    fi
    install_user_from_stdin "$settings" 0644 <<< "$json"
    ok "Enabled ${#VENCORD_PLUGINS[@]} curated Vencord plugins in $settings"
}

main() {
    stage_init "GNOME Stage 13 — Vencord for Discord (opt-in)"
    require_network
    detect_target_user

    step "Discord (RPM)"
    install_pkgs --no-weak-deps discord

    local arch
    case $(uname -m) in
        x86_64) arch=x86_64 ;;
        *) die "Vencord Installer CLI is only available for x86_64 (found: $(uname -m))" ;;
    esac

    local bin_dir="$TARGET_HOME/.local/bin"
    local bin="$bin_dir/vencord-installer"
    local dl_dir="$TARGET_HOME/.cache/vencord-dl"
    local archive="$dl_dir/VencordInstallerCli-linux"
    local url="https://github.com/Vencord/Installer/releases/download/v${VENCORD_INSTALLER_VERSION}/VencordInstallerCli-linux"

    step "Vencord Installer CLI v${VENCORD_INSTALLER_VERSION} (${arch})"
    if installer_hash_ok "$bin"; then
        info "Vencord Installer CLI already installed at pinned hash: $bin"
    elif (( DRY_RUN )); then
        info "[dry-run] would download $url, verify sha256, and install to $bin"
    else
        ensure_owned_dir "$bin_dir" "$dl_dir"
        ensure_downloaded_verified "$url" "$VENCORD_INSTALLER_SHA256" "$archive" \
            "Vencord Installer CLI v${VENCORD_INSTALLER_VERSION}"
        install_user_from_stdin "$bin" 0755 < "$archive"
        run_as_user rm -f "$archive"
        ok "Installed Vencord Installer CLI to $bin"
    fi

    local can_apply=1
    if (( ! DRY_RUN )) && discord_running; then
        if (( ! FORCE_REPAIR )) && vencord_patched "$TARGET_HOME" \
            && { (( ! WITH_PLUGINS )) || plugins_preset_applied; }; then
            info "Discord is running; Vencord is already patched and configured."
        else
            warn "Discord is currently running. Close it and re-run: sudo $0"
            can_apply=0
        fi
    fi

    if (( can_apply )); then
        if (( ! FORCE_REPAIR )) && vencord_patched "$TARGET_HOME"; then
            info "Discord is already patched with Vencord."
        elif (( DRY_RUN )); then
            info "[dry-run] would run: $bin -install -branch $VENCORD_BRANCH"
        else
            step "Patching Discord with Vencord (branch: ${VENCORD_BRANCH})"
            run_as_user "$bin" -install -branch "$VENCORD_BRANCH"
            vencord_patched "$TARGET_HOME" || die "Vencord installer finished but Discord does not appear patched."
            ok "Discord patched with Vencord."
        fi

        if (( WITH_PLUGINS )); then
            step "Curated Vencord plugin preset (${#VENCORD_PLUGINS[@]} plugins)"
            if plugins_preset_applied; then
                info "Curated Vencord plugin preset already applied."
            elif (( DRY_RUN )); then
                info "[dry-run] would enable ${#VENCORD_PLUGINS[@]} plugins in $TARGET_HOME/.config/Vencord/settings/settings.json"
            else
                apply_plugin_preset
                ok "Curated Vencord plugin preset applied."
            fi
        else
            info "--no-plugins: leaving Vencord plugin settings untouched."
        fi
    fi

    if (( can_apply )); then
        banner "Stage 13 complete — Vencord"
    else
        banner "Stage 13 installed — final apply pending"
    fi
    info "Re-run this script after any Discord update: sudo $0"
    info "Log: $CURRENT_LOG"
}

main "$@"
