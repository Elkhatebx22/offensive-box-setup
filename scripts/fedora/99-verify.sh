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
    for cmd in gcc g++ cmake ninja meson make python3 pip3 node npm yarn uv go git gh rg fd fzf zoxide eza bat tmux nvim jq yq podman podman-compose distrobox shellcheck strace gdb; do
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
