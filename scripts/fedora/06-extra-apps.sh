#!/usr/bin/env bash
# =============================================================================
#  06-extra-apps.sh (GNOME edition, opt-in)
#  Third-party apps from the Windows migration inventory:
#    --tailscale  Tailscale (official repo)   --vscode  VS Code (Microsoft repo)
#    --all        Both (Cloudflare WARP is not included — see README)
# =============================================================================
set -euo pipefail

# shellcheck disable=SC2034  # read by sourced lib helpers
DRY_RUN=0
WITH_TAILSCALE=0
WITH_VSCODE=0

usage() {
    cat <<EOF
Usage: sudo $0 [options]
  --tailscale  Add the official Tailscale repo and install Tailscale.
  --vscode     Add the Microsoft VS Code repo and install code.
  --all        Both of the above.
  --dry-run    Show what would be done without changing the system.
  -h, --help   Show this help.

Cloudflare WARP is not included: Cloudflare's RPM repo has no Fedora 45
metadata yet (only Fedora 44). See README for manual options.
EOF
}

# shellcheck disable=SC2034  # DRY_RUN is read by sourced lib helpers
while (($#)); do
    case $1 in
        --tailscale) WITH_TAILSCALE=1 ;;
        --vscode)    WITH_VSCODE=1 ;;
        --all)       WITH_TAILSCALE=1; WITH_VSCODE=1 ;;
        --dry-run)   DRY_RUN=1 ;;
        -h|--help)   usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
    shift
done

if (( ! WITH_TAILSCALE && ! WITH_VSCODE )); then
    echo "Nothing selected. Use --tailscale, --vscode, or --all." >&2
    usage >&2
    exit 1
fi

# shellcheck source=../../lib/fedora/common.sh
source "$(dirname "$(readlink -f "$0")")/../../lib/fedora/common.sh"

main() {
    stage_init "GNOME Stage 06-extra-apps — third-party apps (opt-in)"
    require_network

    if (( WITH_TAILSCALE )); then
        step "Tailscale (official Tailscale repo)"
        write_if_absent /etc/yum.repos.d/tailscale.repo <<'EOF'
[tailscale-stable]
name=Tailscale stable
baseurl=https://pkgs.tailscale.com/stable/fedora/$basearch
enabled=1
type=rpm
repo_gpgcheck=1
gpgcheck=1
gpgkey=https://pkgs.tailscale.com/stable/fedora/repo.gpg
EOF
        install_pkgs tailscale
        info "After install, sign in with: sudo tailscale up"
    fi

    if (( WITH_VSCODE )); then
        step "Visual Studio Code (Microsoft repo)"
        write_if_absent /etc/yum.repos.d/vscode.repo <<'EOF'
[code]
name=Visual Studio Code
baseurl=https://packages.microsoft.com/yumrepos/vscode
enabled=1
autorefresh=1
type=rpm-md
gpgcheck=1
gpgkey=https://packages.microsoft.com/keys/microsoft.asc
EOF
        install_pkgs code
    fi

    stage_done "Stage 06-extra-apps complete"
}

main "$@"
