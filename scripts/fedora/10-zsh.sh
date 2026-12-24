#!/usr/bin/env bash
# =============================================================================
#  10-zsh.sh  (shared Fedora stage — GNOME-optional)
#  Installs zsh + fish-like inline autocomplete and configures kitty terminal:
#    - zsh, zsh-autosuggestions, zsh-syntax-highlighting, kitty,
#      xdg-terminal-exec (manifests/fedora-user-apps.ini [shell])
#    - official kitty nightly binary (FriBidi bidi/Arabic layout) in
#      ~/.local/kitty.app with ~/.local/bin symlinks + user kitty.desktop
#      (stable kitty 0.51 has no bidirectional text support)
#    - ~/.zshrc from dotfiles/zshrc (existing file backed up as .zshrc.orig-f45)
#    - ~/.config/kitty/* from dotfiles/kitty/* (existing backed up *.orig-f45)
#    - ~/.config/xdg-terminals.list + ~/.config/environment.d/*.conf
#    - kitty's bundled Nerd Font symbol fonts for other apps (user fonts)
#    - sets the login shell to zsh
#    - sets GNOME default terminal to kitty + updates user session environment
#
#  Usage: sudo ./scripts/fedora/10-zsh.sh [--dry-run] [--force-dotfiles]
#  Env:   KITTY_NIGHTLY_REFRESH=1 re-downloads the latest nightly kitty build.
# =============================================================================
set -euo pipefail

DRY_RUN=0
FORCE_DOTFILES=0
KITTY_NIGHTLY_BASE="https://github.com/kovidgoyal/kitty/releases/download/nightly"
# Mutable nightly tag: pin the exact archive hashes deliberately. Update these
# together when refreshing the nightly build.
KITTY_NIGHTLY_SHA256_X86_64="${KITTY_NIGHTLY_SHA256_X86_64:-b88d2f37195c4c8f2417402232f0461b54e2c6573590234b68a510d5393fdb4b}"
KITTY_NIGHTLY_SHA256_ARM64="${KITTY_NIGHTLY_SHA256_ARM64:-9c90b35b2a6f1612cc2ce9f216e13d033807db638ce522f06b3363ecbdc08a27}"

usage() {
    cat <<EOF
Usage: sudo $0 [--dry-run] [--force-dotfiles]
  --dry-run         Show what would be done without changing the system.
  --force-dotfiles  Overwrite modified dotfiles even when a .orig-f45 backup exists.
  -h, --help        Show this help.

Installs zsh + autosuggestions and kitty terminal defaults for SUDO_USER:
  - installs zsh, zsh-autosuggestions, zsh-syntax-highlighting, kitty,
    xdg-terminal-exec
  - installs official kitty nightly (bidi/Arabic FriBidi support) to
    ~/.local/kitty.app, symlinks kitty/kitten into ~/.local/bin and writes a
    user ~/.local/share/applications/kitty.desktop pointing at it
  - installs dotfiles/zshrc as ~/.zshrc (existing kept as ~/.zshrc.orig-f45)
  - installs dotfiles/kitty/* into ~/.config/kitty (backups as *.orig-f45)
  - modified dotfiles are preserved on re-run; pass --force-dotfiles to overwrite
  - installs xdg-terminals.list and environment.d TERMINAL/SHELL defaults
  - installs Nerd Font symbol fonts into ~/.local/share/fonts for other apps
  - sets the login shell to zsh
  - sets GNOME default terminal to kitty when GNOME Shell is installed
    (skipped on Hyprland-only machines) and refreshes the user session env

Set KITTY_NIGHTLY_REFRESH=1 to reinstall the hash-pinned nightly build.

Afterwards open a new kitty window: it starts zsh with fish-like gray inline
suggestions (accept with Right arrow / End; Alt+F accepts one word). Existing
kitty windows keep the old binary until reopened.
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
source "$(dirname "$(readlink -f "$0")")/../../lib/fedora/common.sh"

# shellcheck disable=SC2034  # read by lib/fedora/user.sh when building commands
USER_RUN_DBUS=1

install_kitty_dotfiles() {
    local src_dir="$ROOT_DIR/dotfiles/kitty"
    local f
    [[ -d $src_dir ]] || die "Kitty dotfiles not found: $src_dir"
    for f in kitty.conf dank-tabs.conf dank-theme.conf itachi.jpg luffy.png; do
        install_user_file "$src_dir/$f" "$TARGET_HOME/.config/kitty/$f" 0644 "$FORCE_DOTFILES"
    done
}

install_terminal_dotfiles() {
    install_user_file "$ROOT_DIR/dotfiles/xdg-terminals.list" \
        "$TARGET_HOME/.config/xdg-terminals.list" 0644 "$FORCE_DOTFILES"
    install_user_file "$ROOT_DIR/dotfiles/environment.d/10-shell.conf" \
        "$TARGET_HOME/.config/environment.d/10-shell.conf" 0644 "$FORCE_DOTFILES"
    install_user_file "$ROOT_DIR/dotfiles/environment.d/10-terminal.conf" \
        "$TARGET_HOME/.config/environment.d/10-terminal.conf" 0644 "$FORCE_DOTFILES"
}

install_nerd_symbols() {
    local src_dir="/usr/lib64/kitty/fonts"
    local dest_dir="$TARGET_HOME/.local/share/fonts/kitty-nerd-symbols"
    local src_files=(SymbolsNerdFont-Regular.ttf SymbolsNerdFontMono-Regular.ttf LICENSE)
    local f needs_install=0

    if [[ ! -f $src_dir/SymbolsNerdFont-Regular.ttf || ! -f $src_dir/SymbolsNerdFontMono-Regular.ttf ]]; then
        warn "kitty bundled Nerd Font symbol fonts not found in $src_dir — skipped."
        return 0
    fi

    for f in "${src_files[@]}"; do
        [[ -f $src_dir/$f ]] || continue
        if ! cmp -s "$src_dir/$f" "$dest_dir/$f"; then
            needs_install=1
            break
        fi
    done
    if (( ! needs_install )); then
        ok "Nerd Font symbol fonts already installed in $dest_dir."
        return 0
    fi

    if (( DRY_RUN )); then
        info "[dry-run] would install Nerd Font symbol fonts to $dest_dir and refresh font cache"
        _log_write "DRYRUN install Nerd Font symbols -> ${dest_dir}"
        return 0
    fi

    ensure_owned_dir "$dest_dir"
    for f in "${src_files[@]}"; do
        [[ -f $src_dir/$f ]] || continue
        install_user_from_stdin "$dest_dir/$f" 0644 < "$src_dir/$f"
    done
    run_as_user fc-cache -f "$TARGET_HOME/.local/share/fonts"
    ok "Installed Nerd Font symbol fonts to $dest_dir."
}

kitty_has_bidi() {
    local app_dir=$1
    [[ -x $app_dir/bin/kitty ]] || return 1
    # nightly/1.0+ bundles FriBidi for ECMA-48 bidirectional text (CSI 8 h)
    compgen -G "$app_dir/lib/libfribidi.so*" >/dev/null
}

install_kitty_nightly() {
    local app_dir="$TARGET_HOME/.local/kitty.app"
    local bin_dir="$TARGET_HOME/.local/bin"
    local apps_dir="$TARGET_HOME/.local/share/applications"
    local desktop="$apps_dir/kitty.desktop"

    local arch sha pin
    case "$(uname -m)" in
        x86_64)
            arch=x86_64
            sha=$KITTY_NIGHTLY_SHA256_X86_64
            ;;
        aarch64|arm64)
            arch=arm64
            sha=$KITTY_NIGHTLY_SHA256_ARM64
            ;;
        *)
            warn "kitty nightly binaries unsupported on $(uname -m) — skipped."
            return 0
            ;;
    esac
    [[ -n $sha ]] || die "No sha256 pinned for kitty nightly (${arch}); refusing unverified download."
    pin="${arch}|${sha}"
    local stamp="$app_dir/.kitty-nightly-pin"
    [[ ! -L $app_dir ]] || die "Refusing symlinked kitty app directory: $app_dir"
    [[ ! -e $app_dir || -d $app_dir ]] || die "kitty app path exists and is not a directory: $app_dir"

    if kitty_has_bidi "$app_dir" && [[ ${KITTY_NIGHTLY_REFRESH:-0} != 1 ]] \
        && stamp_matches "$stamp" "$pin" "$app_dir/bin/kitty"; then
        ok "kitty nightly (bidi) already installed at pinned hash in $app_dir"
    else
        local url="$KITTY_NIGHTLY_BASE/kitty-nightly-${arch}.txz"

        if (( DRY_RUN )); then
            info "[dry-run] would download official kitty nightly ($url), verify sha256 ${sha:0:12}"
            info "[dry-run] would extract it to $app_dir, link kitty/kitten in $bin_dir and write $desktop"
            _log_write "DRYRUN install kitty nightly -> ${app_dir}"
        else
            local dl_dir="$TARGET_HOME/.cache/kitty-nightly"
            local archive="$dl_dir/kitty-nightly-${arch}.txz"
            local tmp="$dl_dir/extract"
            ensure_owned_dir "$dl_dir" "$bin_dir" "$apps_dir"
            info "Downloading kitty nightly (bidi/Arabic layout support)..."
            ensure_downloaded_verified "$url" "$sha" "$archive" "kitty nightly (${arch})" --retry 3
            assert_safe_archive "$archive" tar
            # The official tarball contains bin/, lib/, share/ at its root;
            # kitty's installer extracts it into a directory named kitty.app.
            run_as_user rm -rf "$tmp"
            ensure_owned_dir "$tmp" "$tmp/kitty.app"
            run_as_user tar -xJf "$archive" -C "$tmp/kitty.app"
            [[ -x $tmp/kitty.app/bin/kitty ]] || die "kitty nightly archive did not contain bin/kitty"
            kitty_has_bidi "$tmp/kitty.app" || die "Downloaded kitty nightly lacks FriBidi (libfribidi)"
            run_as_user rm -rf "${app_dir}.old"
            if [[ -e $app_dir ]]; then
                run_as_user mv "$app_dir" "${app_dir}.old"
            fi
            run_as_user mv "$tmp/kitty.app" "$app_dir"
            write_stamp "$stamp" "$pin" "$app_dir/bin/kitty"
            run_as_user rm -rf "${app_dir}.old" "$tmp"
            ok "Installed kitty nightly to $app_dir"
        fi
    fi

    if [[ ! -x $app_dir/bin/kitty ]] && (( ! DRY_RUN )); then
        return 0
    fi

    local name target dest
    for name in kitty kitten; do
        target="$app_dir/bin/$name"
        dest="$bin_dir/$name"
        if [[ -L $dest && $(readlink -f "$dest") == "$target" ]]; then
            ok "$dest -> $target already up to date."
        elif (( DRY_RUN )); then
            if [[ -e $dest && ! -L $dest && ! -e ${dest}.orig-f45 ]]; then
                info "[dry-run] would back up $dest -> ${dest}.orig-f45"
            fi
            info "[dry-run] would symlink $dest -> $target"
            _log_write "DRYRUN symlink ${dest} -> ${target}"
        else
            ensure_owned_dir "$bin_dir"
            assert_not_symlink_path "$dest"
            if [[ -e $dest && ! -L $dest ]]; then
                backup_user_file "$dest"
            fi
            run_as_user ln -sfn "$target" "$dest"
            ok "Symlinked $dest -> $target"
        fi
    done

    local app_desktop="$app_dir/share/applications/kitty.desktop"
    local icon="$app_dir/share/icons/hicolor/256x256/apps/kitty.png"
    [[ -L $app_desktop ]] && die "Refusing symlinked kitty.desktop inside app dir: $app_desktop"
    if [[ ! -f $app_desktop ]]; then
        if (( DRY_RUN )); then
            info "[dry-run] would write $desktop (Exec=$app_dir/bin/kitty)"
            _log_write "DRYRUN install ${desktop}"
            return 0
        fi
        die "kitty nightly archive did not include $app_desktop"
    fi
    local rendered
    rendered=$(sed -e "s|^TryExec=.*|TryExec=$app_dir/bin/kitty|" \
                   -e "s|^Exec=.*|Exec=$app_dir/bin/kitty|" \
                   -e "s|^Icon=.*|Icon=$icon|" "$app_desktop")
    [[ -L $desktop ]] && die "Refusing symlinked desktop entry: $desktop"

    if [[ -f $desktop && "$(<"$desktop")" == "$rendered" ]]; then
        ok "$desktop already up to date."
    elif (( DRY_RUN )); then
        info "[dry-run] would write $desktop (Exec=$app_dir/bin/kitty)"
        _log_write "DRYRUN install ${desktop}"
    else
        ensure_owned_dir "$apps_dir"
        install_user_from_stdin "$desktop" 0644 <<< "$rendered"
        ok "Installed user desktop entry $desktop"
    fi
}

apply_terminal_defaults() {
    # GNOME is optional in the smart installer (Hyprland-only path). Only touch
    # GNOME's default terminal gsettings when GNOME Shell is actually present.
    if ! pkg_installed gnome-shell; then
        info "GNOME Shell not installed — skipping GNOME default terminal gsettings."
        return 0
    fi
    if (( DRY_RUN )); then
        info "[dry-run] would set GNOME default terminal to kitty (exec + exec-arg)"
        _log_write "DRYRUN gsettings GNOME default terminal -> kitty"
        return 0
    fi
    apply_gsettings org.gnome.desktop.default-applications.terminal exec "'kitty'"
    apply_gsettings org.gnome.desktop.default-applications.terminal exec-arg "'--'"
}

update_user_session_env() {
    if (( DRY_RUN )); then
        info "[dry-run] would set user env: TERMINAL=kitty SHELL=/usr/bin/zsh"
        _log_write "DRYRUN user env TERMINAL=kitty SHELL=/usr/bin/zsh"
        return 0
    fi
    if [[ ! -S /run/user/$TARGET_UID/bus ]]; then
        warn "No user D-Bus session at /run/user/$TARGET_UID/bus; env applies at next login via environment.d."
        return 0
    fi

    if run_as_user_try systemctl --user set-environment TERMINAL=kitty SHELL=/usr/bin/zsh; then
        ok "Updated systemd --user environment: TERMINAL=kitty SHELL=/usr/bin/zsh"
    else
        warn "Could not update systemd --user environment; environment.d applies at next login."
    fi
    if ! run_as_user_try dbus-update-activation-environment TERMINAL=kitty SHELL=/usr/bin/zsh; then
        warn "Could not update D-Bus activation environment; environment.d applies at next login."
    fi
}

main() {
    stage_init "Fedora Stage 10 — Zsh shell + kitty terminal"
    detect_target_user

    step "zsh + terminal packages"
    install_pkg_section "$SYS_APPS_FILE" shell --no-weak-deps

    step "Kitty nightly (bidi layout for Arabic)"
    install_kitty_nightly

    step "Install ~/.zshrc"
    install_user_file "$ROOT_DIR/dotfiles/zshrc" "$TARGET_HOME/.zshrc" 0644 "$FORCE_DOTFILES"

    step "Install kitty config"
    install_kitty_dotfiles

    step "Terminal selector + environment.d"
    install_terminal_dotfiles

    step "Nerd Font symbol fonts (for non-kitty apps)"
    install_nerd_symbols

    step "Default login shell"
    local zsh_bin current_shell
    zsh_bin=$(command -v zsh 2>/dev/null || true)
    zsh_bin=${zsh_bin:-/usr/bin/zsh}
    current_shell=$(getent passwd "$TARGET_USER" | cut -d: -f7)
    if [[ $current_shell == *zsh ]]; then
        ok "Login shell for ${TARGET_USER} is already zsh (${current_shell})."
    else
        info "Setting login shell for ${TARGET_USER}: ${current_shell} -> ${zsh_bin}"
        run usermod -s "$zsh_bin" "$TARGET_USER"
    fi

    step "GNOME default terminal -> kitty (when GNOME is installed)"
    apply_terminal_defaults

    step "User session environment"
    update_user_session_env

    stage_done "Stage 10 complete"
    info "Open a new kitty window to start using zsh + autosuggestions, Arabic bidi layout and kitty shortcuts."
    info "Accept the gray suggestion with Right arrow / End; Alt+F accepts one word."
    info "Kitty shortcuts: Ctrl+Shift+C/V copy/paste, Ctrl+Shift+T new tab, Ctrl+Shift+N new window (see docs/kitty-shortcuts.md)."
}

main "$@"
