#!/usr/bin/env bash
# =============================================================================
#  dotfiles.sh  (Hyprland edition — OPTIONAL, run as your normal user!)
#  Copies the bundled Hyprland / Dux Files / Thunar dotfiles from dotfiles/ into
#  ~/.config and sets the Hyprland/DMS wallpaper to ~/.config/hypr/background.jpg
#  - configures Dux Files as the default file manager and Hyprland file-chooser
#    portal backend (Thunar stays installed as a fallback)
#  - shared kitty config stays managed by scripts/fedora/10-zsh.sh
#  - GNOME wallpaper stays managed by scripts/fedora/09-gnome-appearance.sh
#  - existing files are backed up once as <file>.orig-f45
#  - modified destinations are preserved once a backup exists; pass
#    --force-dotfiles to overwrite them
#  - /home/memo paths inside the dotfiles are rewritten to your $HOME
#  - applies the clean DMS desktop defaults (hide bar/dock/screen corners,
#    borderless gap-free layout); SUPER+SHIFT+B toggles overlays on demand
#
#  Usage: ./scripts/fedora/dotfiles.sh [--dry-run] [--force-dotfiles]
#         (do NOT run with sudo)
# =============================================================================
set -euo pipefail

# shellcheck disable=SC2034  # read by sourced lib helpers
EDITION="hyprland"
# shellcheck disable=SC2034  # read by sourced lib helpers
SCRIPT_NAME="dotfiles"
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
DRY_RUN=0
FORCE_DOTFILES=0
RENDER_TMP=""

usage() {
    cat <<EOF
Usage: ./scripts/fedora/${0##*/} [--dry-run] [--force-dotfiles]
  --dry-run         Show what would be done without writing any files.
  --force-dotfiles  Overwrite modified dotfiles even when a .orig-f45 backup exists.
  -h, --help        Show this help.

Run as your normal user (no sudo). Installs from dotfiles/ at the repo root:
  hypr   -> ~/.config/hypr
  Thunar -> ~/.config/Thunar (fallback file manager)

Existing files are backed up once as <file>.orig-f45. Once a backup exists,
modified destinations are kept on re-run unless --force-dotfiles is passed.

When dfiles is installed:
  - sets dev.duxlabs.files.desktop as the default handler for directories,
    trash, sftp and smb URIs;
  - configures Dux Files as the Hyprland file-chooser portal backend
    (per-user ~/.config/xdg-desktop-portal/hyprland-portals.conf, with gtk
    kept as fallback). Re-login or run
    `systemctl --user restart xdg-desktop-portal.service` in Hyprland.

Sets the Hyprland/DMS wallpaper to ~/.config/hypr/background.jpg:
  - uses running DMS IPC when available;
  - otherwise merges wallpaperPath into ~/.local/state/dms/session.json
    (existing file backed up once as session.json.orig-f45).

The shared kitty config (Arabic/bidi + shortcuts) is left untouched.
The GNOME wallpaper (dotfiles/background.jpg) is installed by
scripts/fedora/09-gnome-appearance.sh.

DMS desktop overlays:
  - applies clean defaults from dotfiles/hypr/scripts/desktop-mode.sh:
    bar/dock/screen corners hidden and 0 gaps/border/radius;
  - SUPER+SHIFT+B toggles bar/dock/corners on and off.
EOF
}

for a in "$@"; do
    case $a in
        --dry-run) DRY_RUN=1 ;;
        --force-dotfiles) FORCE_DOTFILES=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $a" >&2; usage >&2; exit 1 ;;
    esac
done

# shellcheck source=../../lib/fedora/common.sh
source "$SCRIPT_DIR/../../lib/fedora/common.sh"

user_stage_init
banner "Hyprland add-on optional — dotfiles for ${TARGET_USER}"

DOTFILES_DIR="$ROOT_DIR/dotfiles"
[[ -n $DOTFILES_DIR && -d $DOTFILES_DIR ]] \
    || die "dotfiles/ directory not found in repository: $DOTFILES_DIR"

cleanup_render_tmp() {
    if [[ -n ${RENDER_TMP:-} ]]; then
        rm -f -- "$RENDER_TMP"
    fi
    return 0
}
trap cleanup_render_tmp EXIT

install_dotfile() {
    # install_dotfile <src> <dest> — symlink-safe, backup-preserving install.
    # Text files have the literal /home/memo prefix rewritten to TARGET_HOME.
    local src=$1 dest=$2 escaped
    case "$src" in
        *.jpg|*.jpeg|*.png|*.gif|*.webp)
            install_user_file "$src" "$dest" 0644 "$FORCE_DOTFILES" "$dest"
            ;;
        *)
            escaped=$(printf '%s' "$TARGET_HOME" | sed 's/[\\&|]/\\&/g')
            RENDER_TMP=$(mktemp) || die "mktemp failed for dotfile rendering"
            if ! sed "s|/home/memo|${escaped}|g" "$src" > "$RENDER_TMP"; then
                rm -f -- "$RENDER_TMP"
                RENDER_TMP=""
                die "Failed to render dotfile: $src"
            fi
            install_user_file "$RENDER_TMP" "$dest" 0644 "$FORCE_DOTFILES" "$dest"
            rm -f -- "$RENDER_TMP"
            RENDER_TMP=""
            ;;
    esac
}

set_hyprland_wallpaper() {
    local wallpaper="$TARGET_HOME/.config/hypr/background.jpg"
    local session_file="${XDG_STATE_HOME:-$TARGET_HOME/.local/state}/dms/session.json"

    if [[ $DRY_RUN == 1 ]]; then
        info "[dry-run] would set DMS wallpaper to: $wallpaper"
        _log_write "DRYRUN set DMS wallpaper: $wallpaper"
        return 0
    fi

    if [[ -L $wallpaper || ! -f $wallpaper ]]; then
        warn "Hyprland wallpaper not found (skipped): $wallpaper"
        return 0
    fi

    if command -v dms >/dev/null 2>&1; then
        local dms_out=""
        if dms_out=$(timeout 5 dms ipc call wallpaper set "$wallpaper" 2>&1) \
            && [[ $dms_out == *"SUCCESS:"* ]]; then
            ok "Set DMS wallpaper: $wallpaper"
            return 0
        fi
        _log_write "INFO  DMS IPC unavailable; updating ${session_file}"
    fi

    if ! command -v python3 >/dev/null 2>&1; then
        warn "python3 not found — could not update ${session_file}; set wallpaper in DMS Settings."
        return 0
    fi

    if [[ -L $session_file ]]; then
        warn "Refusing symlinked DMS session file: ${session_file}"
        return 0
    fi
    if [[ -e $session_file && ! -f $session_file ]]; then
        warn "Cannot update DMS wallpaper: ${session_file} is not a regular file."
        return 0
    fi
    if [[ -f $session_file ]] && ! python3 -c \
        'import json, sys; data = json.load(open(sys.argv[1], encoding="utf-8")); assert isinstance(data, dict)' \
        "$session_file" 2>/dev/null; then
        warn "Cannot update DMS wallpaper: ${session_file} is not a JSON object."
        return 0
    fi

    ensure_owned_dir "$(dirname "$session_file")"
    backup_user_file "$session_file"

    local rendered
    if ! rendered=$(python3 - "$session_file" "$wallpaper" <<'PY'
import json
import os
import sys

session_file, wallpaper = sys.argv[1], sys.argv[2]
data = {}
if os.path.exists(session_file):
    with open(session_file, encoding="utf-8") as fh:
        raw = fh.read().strip()
    if raw:
        data = json.loads(raw)
    if not isinstance(data, dict):
        raise SystemExit(f"not a JSON object: {session_file}")

if data.get("perMonitorWallpaper"):
    data["perMonitorWallpaper"] = False
if data.get("perModeWallpaper"):
    data["wallpaperPathLight"] = wallpaper
    data["wallpaperPathDark"] = wallpaper
data["wallpaperPath"] = wallpaper
print(json.dumps(data, indent=2))
PY
    ); then
        warn "Could not update DMS wallpaper state (${session_file}); set it in DMS Settings."
        return 0
    fi

    install_user_from_stdin "$session_file" 0644 <<< "$rendered"
    ok "Configured DMS wallpaper: $wallpaper (${session_file})"
}

configure_dms_clean_desktop() {
    local script="$DOTFILES_DIR/hypr/scripts/desktop-mode.sh"
    local settings="$TARGET_HOME/.config/dms/settings.json"
    if [[ ! -f $script ]]; then
        warn "desktop-mode.sh not found — skipping clean DMS desktop setup."
        return 0
    fi
    if (( DRY_RUN )); then
        info "[dry-run] would hide DMS bar/dock/screen-corners and set 0 gaps/border/radius"
        _log_write "DRYRUN apply clean DMS desktop settings"
        return 0
    fi
    if DMS_SETTINGS_FILE="$settings" bash "$script" clean; then
        ok "Applied clean DMS desktop settings (bar/dock/corners hidden; SUPER+SHIFT+B toggles overlays)."
    else
        warn "Could not fully apply clean DMS desktop settings; run: bash \"$TARGET_HOME/.config/hypr/scripts/desktop-mode.sh\" clean"
    fi
}

configure_dfiles() {
    if ! command -v dfiles >/dev/null 2>&1; then
        warn "dfiles not found — skipping Dux Files desktop integration."
        return 0
    fi
    if [[ ! -f /usr/share/applications/dev.duxlabs.files.desktop ]]; then
        warn "Dux Files desktop entry not found — skipping default file manager setup."
        return 0
    fi

    if (( DRY_RUN )); then
        info "[dry-run] would set Dux Files as default for inode/directory, trash, sftp, smb"
        info "[dry-run] would run: dfiles portal install --no-restart (Hyprland portal config)"
        _log_write "DRYRUN configure Dux Files default handler + Hyprland portal"
        return 0
    fi

    local mt
    for mt in inode/directory x-scheme-handler/trash x-scheme-handler/sftp x-scheme-handler/smb; do
        run_as_user xdg-mime default dev.duxlabs.files.desktop "$mt"
    done
    ok "Set Dux Files as default handler for directories, trash, sftp and smb."

    local run_dir
    run_dir=$(mktemp -d "${TMPDIR:-/tmp}/dfiles-portal.XXXXXX") \
        || die "mktemp failed for Dux Files portal setup"
    # Run an isolated instance (separate runtime dir, no live session bus) so a
    # running GNOME/other-session dfiles daemon cannot intercept the request
    # and write the wrong <desktop>-portals.conf.
    if ! run_as_user_try env \
        XDG_CURRENT_DESKTOP="Hyprland" \
        XDG_RUNTIME_DIR="$run_dir" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=$run_dir/no-session-bus" \
        dfiles portal install --no-restart; then
        rm -rf -- "$run_dir"
        die "Failed to configure Dux Files portal for Hyprland"
    fi
    rm -rf -- "$run_dir"
    ok "Configured Dux Files as the Hyprland file-chooser portal backend."
    info "Restart xdg-desktop-portal.service in Hyprland (or re-login) to activate it."
}

info "Source: ${DOTFILES_DIR}  ->  ${TARGET_HOME}/.config"

copied=0
for comp in hypr Thunar; do
    src_root="$DOTFILES_DIR/$comp"
    [[ -d $src_root ]] || { warn "Missing dotfiles/$comp — skipped."; continue; }
    while IFS= read -r -d '' src; do
        rel=${src#"$src_root"/}
        dest="$TARGET_HOME/.config/$comp/$rel"
        install_dotfile "$src" "$dest"
        copied=$((copied + 1))
    done < <(find "$src_root" -type f -print0 | sort -z)
done

if [[ $DRY_RUN == 1 ]]; then
    info "[dry-run] would process ${copied} file(s) — nothing changed."
else
    ok "Processed ${copied} dotfile(s) into ${TARGET_HOME}/.config."
    info "Existing files are kept as *.orig-f45 backups; modified files are kept unless --force-dotfiles is passed."
fi

step "Dux Files desktop integration"
configure_dfiles

step "Hyprland / DMS wallpaper"
set_hyprland_wallpaper

step "DMS clean desktop"
configure_dms_clean_desktop
info "Log: $CURRENT_LOG"
