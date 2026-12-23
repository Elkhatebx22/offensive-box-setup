#!/usr/bin/env bash
# =============================================================================
#  07-spicetify.sh  (GNOME edition, opt-in)
#  Installs Spotify (system Flathub Flatpak) if missing, installs the Spicetify
#  CLI + Marketplace + Material-Ocean theme for the invoking user, configures
#  Flatpak paths, patches Spotify, and applies the setup.
#
#  Usage: sudo ./scripts/fedora/07-spicetify.sh [--dry-run]
#
#  Notes:
#   - Spicetify CLI/Marketplace are downloaded from official GitHub releases
#     (pinned versions below; override with SPICETIFY_VERSION/MARKETPLACE_VERSION).
#   - Material-Ocean theme (GPL-3.0, pinned commit, legacy 2023 CSS theme):
#     https://github.com/material-ocean/Spotify-Theme
#     Color scheme works on Spotify 1.2.95 / Spicetify 2.46.7; a few old CSS
#     selectors are harmless no-ops (see README audit notes).
#   - Spotify must be launched and signed in once so its prefs file exists
#     before Spicetify can apply; close Spotify before running.
#   - Re-run after `flatpak update com.spotify.Client` (updates replace the
#     patched files in the Flatpak deployment).
# =============================================================================
set -euo pipefail

DRY_RUN=0
SPICETIFY_VERSION="${SPICETIFY_VERSION:-2.46.7}"
MARKETPLACE_VERSION="${MARKETPLACE_VERSION:-1.0.12}"
MATERIAL_OCEAN_REF="${MATERIAL_OCEAN_REF:-b120d7476183d17ceff2ae6a14e955c6bc3b5561}"
SPICETIFY_SHA256="${SPICETIFY_SHA256:-}"
MARKETPLACE_SHA256="${MARKETPLACE_SHA256:-}"
MARKETPLACE_THEME_SHA256="${MARKETPLACE_THEME_SHA256:-}"
MATERIAL_OCEAN_COLOR_SHA256="${MATERIAL_OCEAN_COLOR_SHA256:-}"
MATERIAL_OCEAN_CSS_SHA256="${MATERIAL_OCEAN_CSS_SHA256:-}"
if [[ $SPICETIFY_VERSION == 2.46.7 && $(uname -m) == x86_64 ]]; then
    SPICETIFY_SHA256="${SPICETIFY_SHA256:-be73b8c82c445f0d5425ef6044d5d46330fb7a3413d81031225c71bba55bb3e2}"
fi
if [[ $MARKETPLACE_VERSION == 1.0.12 ]]; then
    MARKETPLACE_SHA256="${MARKETPLACE_SHA256:-43c8ccff189636cf2a8e8b5ca77e87487d22599ff8dc53b692170f92cbbb4e16}"
    MARKETPLACE_THEME_SHA256="${MARKETPLACE_THEME_SHA256:-802c83f4f822eb254f60ef34ea8c53ea9d97889b9e886ac532e42953b9548fb2}"
fi
if [[ $MATERIAL_OCEAN_REF == b120d7476183d17ceff2ae6a14e955c6bc3b5561 ]]; then
    MATERIAL_OCEAN_COLOR_SHA256="${MATERIAL_OCEAN_COLOR_SHA256:-af04528b47bf8b1fa01df65c97b362a6d03b6e08c53de59b3a557a0f8774d720}"
    MATERIAL_OCEAN_CSS_SHA256="${MATERIAL_OCEAN_CSS_SHA256:-177b4111d3ec07584de8dd59212be29430d3ec3d91d4a64d09d77ab1a447d6be}"
fi

usage() {
    cat <<EOF
Usage: sudo $0 [--dry-run]
  Installs Spotify (Flathub Flatpak, system-wide) if missing, installs the
  Spicetify CLI, Marketplace and Material-Ocean theme for the invoking user,
  configures the Flatpak spotify_path/prefs_path, patches Spotify, and applies
  the Material-Ocean palette + Marketplace.
  --dry-run   Show what would be done without changing the system.
  -h, --help  Show this help.

Re-run this script after a Spotify Flatpak update to re-apply Spicetify.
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

ensure_path_line() {
    local rcfile=$1
    local marker="$TARGET_HOME/.spicetify"
    [[ ! -L $rcfile && ! -d $rcfile ]] || die "Refusing symlinked/non-file shell rc: $rcfile"
    # Match either the absolute path or the literal ~/.spicetify form used in dotfiles/zshrc.
    # shellcheck disable=SC2088  # literal tilde in dotfiles, not shell expansion
    if [[ -f $rcfile ]] && { grep -qF "$marker" "$rcfile" || grep -qF '~/.spicetify' "$rcfile"; }; then
        info "PATH entry already present in $rcfile"
        return 0
    fi
    if (( DRY_RUN )); then
        info "[dry-run] would add $marker to PATH in $rcfile"
        return 0
    fi
    local tmp
    tmp=$(mktemp) || die "mktemp failed for PATH line"
    printf '\n# Spicetify CLI\nexport PATH="$PATH:%s"\n' "$marker" > "$tmp"
    chown "$TARGET_USER:$TARGET_GROUP" "$tmp" || { rm -f "$tmp"; die "Failed to hand PATH snippet to ${TARGET_USER}"; }
    chmod 0600 "$tmp"
    if ! run_as_user sh -c 'cat -- "$1" >> "$2"' _ "$tmp" "$rcfile"; then
        rm -f "$tmp"
        die "Failed to update $rcfile"
    fi
    rm -f "$tmp"
    ok "Added Spicetify to PATH in $rcfile"
}

grant_user_write() {
    # Grant only the target user write access without making files world-writable.
    local path=$1 recursive=${2:-0}
    [[ -L $path ]] && die "Refusing symlinked Flatpak path: $path"
    if (( DRY_RUN )); then
        info "[dry-run] would grant ${TARGET_USER} write access to ${path} (recursive=${recursive})"
        _log_write "DRYRUN grant ${TARGET_USER} write access: ${path}"
        return 0
    fi
    command -v setfacl >/dev/null 2>&1 \
        || die "setfacl (acl package) is required to grant ${TARGET_USER} write access to ${path} safely; install acl and re-run."
    if [[ $recursive == 1 ]]; then
        run setfacl -R -P -m "u:${TARGET_USER}:rwX" "$path"
    else
        run setfacl -m "u:${TARGET_USER}:rwx" "$path"
    fi
}

main() {
    stage_init "GNOME Stage 07 — Spotify + Spicetify (opt-in)"
    require_network
    detect_target_user

    step "Spotify (system Flatpak)"
    ensure_flatpak_app com.spotify.Client

    local arch cli_target
    case $(uname -m) in
        x86_64)  arch=x86_64;  cli_target=linux-amd64 ;;
        aarch64) arch=aarch64; cli_target=linux-arm64 ;;
        *) die "Unsupported architecture: $(uname -m)" ;;
    esac

    local sp_dir="$TARGET_HOME/.spicetify"
    local sp_bin="$sp_dir/spicetify"
    local spotify_dir="/var/lib/flatpak/app/com.spotify.Client/${arch}/stable/active/files/extra/share/spotify"
    local prefs_path="$TARGET_HOME/.var/app/com.spotify.Client/config/spotify/prefs"
    local config_dir="$TARGET_HOME/.config/spicetify"
    local mp_dir="$config_dir/CustomApps/marketplace"
    local sp_stamp="$sp_dir/.spicetify-pin"
    local sp_pin="${SPICETIFY_VERSION}|${SPICETIFY_SHA256}"

    [[ -n $SPICETIFY_SHA256 ]] \
        || die "No sha256 pinned for Spicetify CLI v${SPICETIFY_VERSION} on ${arch}; set SPICETIFY_SHA256 deliberately."

    step "Spicetify CLI v${SPICETIFY_VERSION} for ${TARGET_USER}"
    if [[ -x $sp_bin ]] && stamp_matches "$sp_stamp" "$sp_pin"; then
        info "Spicetify CLI already installed at pinned version: $sp_bin"
    elif (( DRY_RUN )); then
        info "[dry-run] would download spicetify-${SPICETIFY_VERSION}-${cli_target}.tar.gz, verify sha256"
        info "[dry-run] would extract it into $sp_dir and chmod +x $sp_bin"
    else
        local sp_tar="$sp_dir/spicetify.tar.gz"
        local sp_url="https://github.com/spicetify/cli/releases/download/v${SPICETIFY_VERSION}/spicetify-${SPICETIFY_VERSION}-${cli_target}.tar.gz"
        ensure_owned_dir "$sp_dir"
        download_verified "$sp_url" "$SPICETIFY_SHA256" "$sp_tar" "Spicetify CLI v${SPICETIFY_VERSION}"
        assert_safe_archive "$sp_tar" tar
        run_as_user tar xzf "$sp_tar" -C "$sp_dir"
        run_as_user chmod +x "$sp_bin"
        run_as_user rm -f "$sp_tar"
        write_stamp "$sp_stamp" "$sp_pin"
        ok "Installed Spicetify CLI to $sp_dir"
    fi

    step "Shell PATH entry"
    local user_shell
    user_shell=$(getent passwd "$TARGET_USER" | cut -d: -f7)
    case $user_shell in
        *zsh)
            ensure_path_line "$TARGET_HOME/.zshrc"
            ;;
        *fish)
            if (( DRY_RUN )); then
                info "[dry-run] would run fish_add_path $sp_dir for $TARGET_USER"
            else
                run_as_user fish_add_path "$sp_dir" || true
            fi
            ;;
        *)
            local updated=0
            if [[ -f "$TARGET_HOME/.bashrc" ]]; then
                ensure_path_line "$TARGET_HOME/.bashrc"
                updated=1
            fi
            if [[ -f "$TARGET_HOME/.bash_profile" ]]; then
                ensure_path_line "$TARGET_HOME/.bash_profile"
                updated=1
            fi
            if (( ! updated )); then
                ensure_path_line "$TARGET_HOME/.bashrc"
            fi
            ;;
    esac

    step "Spicetify Marketplace v${MARKETPLACE_VERSION}"
    local mp_stamp="$mp_dir/.marketplace-pin"
    local mp_pin="${MARKETPLACE_VERSION}|${MARKETPLACE_SHA256}"
    if [[ -f "$mp_dir/manifest.json" ]] && stamp_matches "$mp_stamp" "$mp_pin"; then
        info "Spicetify Marketplace already installed at pinned version."
    elif (( DRY_RUN )); then
        info "[dry-run] would download Marketplace v${MARKETPLACE_VERSION}, verify sha256, and extract into $mp_dir"
    else
        local mp_url="https://github.com/spicetify/marketplace/releases/download/v${MARKETPLACE_VERSION}/marketplace.zip"
        local mp_zip="$config_dir/CustomApps/marketplace-dist.zip"
        local mp_tmp="$config_dir/CustomApps/marketplace-tmp"
        ensure_owned_dir "$config_dir" "$config_dir/CustomApps" "$config_dir/Themes/marketplace"
        download_verified "$mp_url" "$MARKETPLACE_SHA256" "$mp_zip" "Spicetify Marketplace v${MARKETPLACE_VERSION}"
        assert_safe_archive "$mp_zip" zip
        run_as_user rm -rf "$mp_tmp" "$mp_dir"
        run_as_user mkdir -p "$mp_tmp"
        run_as_user python3 -m zipfile -e "$mp_zip" "$mp_tmp"
        if [[ -d "$mp_tmp/marketplace-dist" ]]; then
            run_as_user mv "$mp_tmp/marketplace-dist" "$mp_dir"
        else
            run_as_user mv "$mp_tmp" "$mp_dir"
        fi
        run_as_user rm -rf "$mp_zip" "$mp_tmp"
        write_stamp "$mp_stamp" "$mp_pin"
        ok "Installed Spicetify Marketplace to $mp_dir"
    fi

    local color_ini="$config_dir/Themes/marketplace/color.ini"
    if ! sha256_matches "$color_ini" "$MARKETPLACE_THEME_SHA256"; then
        if (( DRY_RUN )); then
            info "[dry-run] would download Marketplace placeholder theme into $color_ini"
        else
            ensure_owned_dir "$config_dir/Themes/marketplace"
            local color_tmp="$config_dir/Themes/marketplace/.color.ini.tmp"
            download_verified \
                "https://raw.githubusercontent.com/spicetify/marketplace/v${MARKETPLACE_VERSION}/resources/color.ini" \
                "$MARKETPLACE_THEME_SHA256" "$color_tmp" "Marketplace placeholder theme"
            run_as_user mv -f "$color_tmp" "$color_ini"
        fi
    fi

    step "Material-Ocean theme"
    local theme_dir="$config_dir/Themes/Material-Ocean"
    if sha256_matches "$theme_dir/color.ini" "$MATERIAL_OCEAN_COLOR_SHA256" \
        && sha256_matches "$theme_dir/user.css" "$MATERIAL_OCEAN_CSS_SHA256"; then
        info "Material-Ocean theme already installed at pinned version: $theme_dir"
    elif (( DRY_RUN )); then
        info "[dry-run] would install Material-Ocean theme (${MATERIAL_OCEAN_REF:0:7}) into $theme_dir"
    else
        local mo_base="https://raw.githubusercontent.com/material-ocean/Spotify-Theme/${MATERIAL_OCEAN_REF}/Material-Ocean"
        ensure_owned_dir "$theme_dir"
        download_verified "$mo_base/color.ini" "$MATERIAL_OCEAN_COLOR_SHA256" \
            "$theme_dir/.color.ini.tmp" "Material-Ocean color.ini"
        download_verified "$mo_base/user.css" "$MATERIAL_OCEAN_CSS_SHA256" \
            "$theme_dir/.user.css.tmp" "Material-Ocean user.css"
        run_as_user mv -f "$theme_dir/.color.ini.tmp" "$theme_dir/color.ini"
        run_as_user mv -f "$theme_dir/.user.css.tmp" "$theme_dir/user.css"
        ok "Installed Material-Ocean theme to $theme_dir"
    fi

    step "Configuring Spicetify for Flatpak Spotify"
    if [[ ! -d $spotify_dir ]]; then
        if (( DRY_RUN )); then
            warn "[dry-run] Spotify directory not present yet: $spotify_dir"
        else
            die "Spotify Flatpak directory not found: $spotify_dir"
        fi
    else
        grant_user_write "$spotify_dir" 0
        if [[ -d "$spotify_dir/Apps" ]]; then
            grant_user_write "$spotify_dir/Apps" 1
        fi
    fi

    run_as_user "$sp_bin" config spotify_path "$spotify_dir"
    run_as_user "$sp_bin" config prefs_path "$prefs_path"
    run_as_user "$sp_bin" config custom_apps marketplace
    run_as_user "$sp_bin" config inject_css 1
    run_as_user "$sp_bin" config inject_theme_js 0
    run_as_user "$sp_bin" config replace_colors 1
    run_as_user "$sp_bin" config current_theme Material-Ocean
    run_as_user "$sp_bin" config color_scheme Ocean

    local can_apply=1
    if (( ! DRY_RUN )); then
        if [[ ! -f $prefs_path ]]; then
            warn "Spotify prefs not found: $prefs_path"
            warn "Launch Spotify once and sign in, then re-run: sudo $0"
            can_apply=0
        elif pgrep -u "$TARGET_USER" -f '/app/extra/share/spotify/spotify' &>/dev/null; then
            warn "Spotify is currently running. Close it, then re-run: sudo $0"
            can_apply=0
        fi
    fi

    if (( can_apply )); then
        step "Applying Spicetify (backup + apply)"
        run_as_user "$sp_bin" backup apply
    fi

    if (( can_apply )); then
        banner "Spotify + Spicetify complete"
        info "Theme: Material-Ocean (color scheme: Ocean); Marketplace is in the left sidebar."
    else
        banner "Spotify + Spicetify installed — final apply pending"
    fi
    info "After any Spotify Flatpak update, re-run: sudo $0"
    info "Log: $CURRENT_LOG"
}

main "$@"
