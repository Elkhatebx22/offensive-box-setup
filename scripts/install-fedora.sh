#!/usr/bin/env bash
# =============================================================================
#  install-fedora.sh (GNOME edition) — orchestrates all setup stages
#    00 system update + upgrade
#    01 repos + media codecs        (+ --spotify / --spicetify)
#    02 apps + fonts                (+ --flatpak)
#    03 dev toolchain               (+ --optional, --lms)
#    04 KVM / libvirt
#    05 system utilities + services
#    10 zsh + fish-like autosuggestions + kitty GNOME terminal
#    11 GPaste clipboard history (Super+V, Windows-style)
#    12 memory protection (uresourced MemoryLow + 8 GiB Btrfs swapfile)
#    optional: 06-extra-apps (--third-party), 13-vencord (--vencord),
#              08-pentest (--pentest), 09-gnome-appearance (--appearance),
#              14-local-apps (--local-apps)
#    99 verification
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DRY_RUN=0
WITH_OPTIONAL=0
WITH_LMS=0
WITH_FLATPAK=0
WITH_THIRD_PARTY=0
WITH_SPOTIFY=0
WITH_SPICETIFY=0
WITH_PENTEST=0
WITH_APPEARANCE=0
WITH_VENCORD=0
WITH_LOCAL_APPS=0

usage() {
    cat <<EOF
Usage: sudo $0 [options]

Options:
  --dry-run      Preview every stage without changing the system.
  --optional     Include optional dev packages from manifests/fedora-user-apps.ini
                 [dev-optional] (Java 25, Maven).
  --lms          Include the native Frappe/LMS stack from manifests/fedora-user-apps.ini
                 [dev-lms] (MariaDB, Valkey/Redis, build deps; enables
                 mariadb + valkey services).
  --flatpak      Include optional system Flatpak apps from manifests/fedora-user-apps.ini
                 [flatpak] (Brave, Obsidian, Spotify, Notion, TickTick, Xmind,
                 FDM, Termius, Outline client, Trayscale, OBS; Gear Lever is
                 commented out as an optional AppImage manager).
  --third-party  Install opt-in third-party RPM apps via scripts/fedora/06-extra-apps.sh --all
                 (Tailscale, VS Code).
  --spotify      Install Spotify (system Flatpak from Flathub).
  --spicetify    Install Spotify + Spicetify CLI/Marketplace (opt-in third-party
                 CLI from GitHub releases) and apply Marketplace for the user.
  --pentest      Install the opt-in security / web bug-bounty toolchain via
                 scripts/fedora/08-pentest.sh --all (RPMs, user-local uv/go/release
                 tools, jwt_tool, pinned SecLists/Assetnote/gf/nuclei data and
                 wrapper, unified Burp Suite with its bundled JRE, and Caido
                 Desktop + CLI).
  --appearance   Apply the saved GNOME desktop look via
                 scripts/fedora/09-gnome-appearance.sh (Dash to Dock, Blur my Shell,
                 dark/purple theme, Papirus-Dark icons, Bibata cursor,
                 favorite apps, and wallpaper).
  --vencord      Install the pinned Vencord Installer CLI, patch Discord with
                 Vencord, and apply the curated plugin preset via
                 scripts/fedora/13-vencord.sh (close Discord before running).
  --local-apps   Install the pinned local/third-party apps from
                 manifests/fedora-local-apps.ini via scripts/fedora/14-local-apps.sh
                 (Antigravity IDE/App/CLI, GNOME GTK4 Theme Switcher, T3 Code,
                 OpenAI Codex CLI, Pi coding agent).
  -h, --help     Show this help.

The full run starts with Stage 00 (refresh package metadata and upgrade
installed Fedora system packages) before the base stages.
The scripts are idempotent: re-running skips already-installed packages.
EOF
}

while (($#)); do
    case $1 in
        --dry-run)     DRY_RUN=1 ;;
        --optional)    WITH_OPTIONAL=1 ;;
        --lms)         WITH_LMS=1 ;;
        --flatpak)     WITH_FLATPAK=1 ;;
        --third-party) WITH_THIRD_PARTY=1 ;;
        --spotify)     WITH_SPOTIFY=1 ;;
        --spicetify)   WITH_SPICETIFY=1 ;;
        --pentest)     WITH_PENTEST=1 ;;
        --appearance)  WITH_APPEARANCE=1 ;;
        --vencord)     WITH_VENCORD=1 ;;
        --local-apps)  WITH_LOCAL_APPS=1 ;;
        -h|--help)     usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
    shift
done

# shellcheck source=../lib/fedora/common.sh
source "$ROOT_DIR/lib/fedora/common.sh"

stage_init "Fedora 45 GNOME setup — orchestrator"

COMMON_ARGS=()
if (( DRY_RUN )); then COMMON_ARGS+=(--dry-run); fi

info "Stage 00 · System update / upgrade"
bash "$SCRIPTS_DIR/00-system-update.sh" "${COMMON_ARGS[@]}"

info "Stage 01 · RPM Fusion + media codecs"
STAGE1_ARGS=("${COMMON_ARGS[@]}")
if (( WITH_SPICETIFY )); then
    STAGE1_ARGS+=(--spicetify)
elif (( WITH_SPOTIFY )); then
    STAGE1_ARGS+=(--spotify)
fi
bash "$SCRIPTS_DIR/01-repos-media.sh" "${STAGE1_ARGS[@]}"

if (( WITH_THIRD_PARTY )); then
    info "Optional Stage 06-extra-apps · third-party apps (Tailscale / VS Code)"
    bash "$SCRIPTS_DIR/06-extra-apps.sh" --all "${COMMON_ARGS[@]}"
fi

info "Stage 02 · Apps + fonts"
APPS_ARGS=("${COMMON_ARGS[@]}")
if (( WITH_FLATPAK )); then APPS_ARGS+=(--flatpak); fi
bash "$SCRIPTS_DIR/02-apps-fonts.sh" "${APPS_ARGS[@]}"

if (( WITH_VENCORD )); then
    info "Optional Stage 13 · Vencord (Discord client mod)"
    bash "$SCRIPTS_DIR/13-vencord.sh" "${COMMON_ARGS[@]}"
fi

info "Stage 03 · Development toolchain"
DEV_ARGS=("${COMMON_ARGS[@]}")
if (( WITH_OPTIONAL )); then DEV_ARGS+=(--optional); fi
if (( WITH_LMS )); then DEV_ARGS+=(--lms); fi
bash "$SCRIPTS_DIR/03-dev.sh" "${DEV_ARGS[@]}"

info "Stage 04 · KVM / libvirt"
bash "$SCRIPTS_DIR/04-kvm.sh" "${COMMON_ARGS[@]}"

info "Stage 05 · System utilities + services"
bash "$SCRIPTS_DIR/05-system.sh" "${COMMON_ARGS[@]}"

info "Stage 10 · Zsh shell + kitty terminal"
bash "$SCRIPTS_DIR/10-zsh.sh" "${COMMON_ARGS[@]}"

if (( WITH_PENTEST )); then
    info "Optional Stage 08 · security / web pentesting"
    bash "$SCRIPTS_DIR/08-pentest.sh" --all "${COMMON_ARGS[@]}"
fi

if (( WITH_APPEARANCE )); then
    info "Optional Stage 09 · GNOME appearance (dock / theme / wallpaper)"
    bash "$SCRIPTS_DIR/09-gnome-appearance.sh" "${COMMON_ARGS[@]}"
fi

info "Stage 11 · Clipboard history (GPaste, Super+V)"
bash "$SCRIPTS_DIR/11-clipboard.sh" "${COMMON_ARGS[@]}"

info "Stage 12 · Memory protection + swap fallback"
bash "$SCRIPTS_DIR/12-memory.sh" "${COMMON_ARGS[@]}"

if (( WITH_LOCAL_APPS )); then
    info "Optional Stage 14 · pinned local / third-party apps"
    bash "$SCRIPTS_DIR/14-local-apps.sh" "${COMMON_ARGS[@]}"
fi

if (( DRY_RUN )); then
    info "[dry-run] would run: 99-verify.sh"
    banner "Dry run complete — no changes made"
    info "Log: $CURRENT_LOG"
    exit 0
fi

info "Stage 99 · Verification"
if bash "$SCRIPTS_DIR/99-verify.sh"; then
    stage_done "All GNOME stages complete"
    echo "  • Re-login if you were added to the libvirt group."
    echo "  • Open a new kitty window (or run: exec zsh) to enable zsh autosuggestions and Arabic bidi layout."
    echo "  • Re-login to refresh GNOME session env, GPaste, and uresourced protection."
    echo "  • Press Super+V for clipboard history (GNOME notifications: Super+M)."
    echo "  • Re-run verification: sudo $SCRIPTS_DIR/99-verify.sh"
else
    banner "Setup finished — some checks failed"
    echo "  • Review the ✗ lines above. Logs: $LOG_DIR/"
    echo "  • Orchestrator log: $CURRENT_LOG"
    exit 1
fi
