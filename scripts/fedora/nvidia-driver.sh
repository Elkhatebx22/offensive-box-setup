#!/usr/bin/env bash
# =============================================================================
#  nvidia-driver.sh  (Hyprland edition — OPTIONAL)
#  Fedora 45 — NVIDIA proprietary driver installer with GPU branch detection
#
#  Run the GNOME workstation base first (scripts/install-fedora.sh enables RPM Fusion;
#  this script needs RPM Fusion nonfree).
#
#  Branches:
#    auto (default)  guess from GPU name:
#                      Maxwell/Pascal/Volta (GTX 750/9xx/10xx) -> 580
#                      Kepler (GeForce 600/700, GT 6xx/7xx)   -> 470xx
#                      Turing and newer (GTX 16xx, RTX ...)  -> 620
#                      Fermi/older                           -> refused
#    620 | 580 | 470xx  force a specific branch.
#
#  Secure Boot / MOK enrollment is MANUAL (this script only reports status
#  and prints instructions — it never runs mokutil --import).
#
#  Usage:
#    sudo ./scripts/fedora/nvidia-driver.sh [--branch auto|620|580|470xx] [--dry-run]
# =============================================================================
set -euo pipefail

# shellcheck disable=SC2034  # read by sourced lib helpers
EDITION="hyprland"
# shellcheck disable=SC2034  # read by sourced lib helpers
SCRIPT_NAME="nvidia-driver"
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
DRY_RUN=0
BRANCH="auto"

usage() {
    cat <<EOF
Usage: sudo ./scripts/fedora/${0##*/} [options]

Options:
  --branch auto|620|580|470xx   Driver branch (default: auto from GPU name).
  --dry-run                     Show what would be done without changing the system.
  -h, --help                    Show this help.

Notes:
  * 620   = Turing and newer (GTX 16xx, RTX 20xx/30xx/40xx/50xx)
  * 580xx = Maxwell / Pascal / Volta (GTX 750/750 Ti, GTX 9xx, GTX 10xx)
  * 470xx = Kepler (GeForce 600/700, e.g. GT 710) — Xorg-only (no GBM),
            cannot run Hyprland/Wayland; refused by this Hyprland edition.
            Stay on nouveau/NVK for Kepler cards.
  * Fermi/older GPUs are refused as unsupported.
EOF
}

while [[ $# -gt 0 ]]; do
    case $1 in
        --branch)
            [[ $# -ge 2 ]] || { echo "Missing value for --branch" >&2; exit 1; }
            BRANCH=$2; shift 2 ;;
        --branch=*) BRANCH=${1#*=}; shift ;;
        --dry-run)  DRY_RUN=1; shift ;;
        -h|--help)  usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

case $BRANCH in
    auto|620|580|470xx) ;;
    *) echo "Invalid --branch: $BRANCH (expected auto, 620, 580 or 470xx)" >&2; exit 1 ;;
esac

# shellcheck source=../../lib/fedora/common.sh
source "$SCRIPT_DIR/../../lib/fedora/common.sh"

pick_branch() {
    local names=$1
    if grep -Eqi 'GTX 7(4[5-9]|5[0-9])([^0-9]|$)|GTX (9|10)[0-9]{2}([^0-9]|$)|GT 10[0-9]{2}([^0-9]|$)|TITAN (X|V)|Quadro (P|M)|Tesla (P|V|M[0-9]{1,2}([^0-9]|$))' <<< "$names"; then
        echo "580"
    elif grep -Eqi 'GT 7[0-9]{2}([^0-9]|$)|GT [67][0-9]{2}([^0-9]|$)|GTX 7[0-9]{2}([^0-9]|$)|GTX TITAN|GeForce (6|7)[0-9]{2}([^0-9]|$)|Quadro K|GRID K|Tesla K' <<< "$names"; then
        echo "470xx"
    elif grep -Eqi 'GeForce (GTX |GTS |GT )?([2345][0-9]{2}|[6789][0-9]{3})([^0-9]|$)|GeForce ?(2|3|4|FX)|Quadro (FX|NVS|[2-6][0-9]{2,3})|Tesla (C|M[0-9]{3,4})' <<< "$names"; then
        echo "unsupported"
    else
        echo "620"
    fi
}

main() {
    stage_init
    require_network

    banner "Optional — NVIDIA proprietary driver (branch ${BRANCH})"

    # ------------------------------------------------------ preflight repos
    step "Preflight: RPM Fusion must be enabled first"
    if ! repo_enabled rpmfusion-nonfree; then
        if [[ $DRY_RUN == 1 ]]; then
            warn "[dry-run] RPM Fusion is not enabled yet (run the GNOME base setup first: sudo $ROOT_DIR/scripts/install-fedora.sh)."
        else
            die "RPM Fusion is NOT enabled. Run the GNOME base first: sudo $ROOT_DIR/scripts/install-fedora.sh"
        fi
    else
        ok "RPM Fusion is enabled."
    fi

    # --------------------------------------------------------- detect GPU
    step "Detecting GPU"
    local gpu_lines nvidia_names
    gpu_lines=$(gpu_lspci_lines)
    if [[ -z $gpu_lines ]]; then
        warn "Could not read GPU list from lspci — skipping."
        return 0
    fi
    printf '%s\n' "$gpu_lines" | sed 's/^/    /'
    if ! has_nvidia_gpu; then
        warn "No NVIDIA GPU detected (not a 10de: device)."
        info "Non-NVIDIA GPUs use the in-kernel drivers — nothing to install here."
        return 0
    fi
    nvidia_names=$(grep -i '10de:' <<< "$gpu_lines" || true)

    if [[ $BRANCH == auto ]]; then
        BRANCH=$(pick_branch "$nvidia_names")
        info "Auto-detected driver branch: ${BRANCH}"
        info "(heuristic — override with --branch if this looks wrong)"
    else
        info "Using requested driver branch: ${BRANCH}"
    fi

    if [[ $BRANCH == unsupported ]]; then
        err "This NVIDIA GPU predates Kepler and is not supported by the available"
        err "Fedora 45 driver branches. Stay on nouveau/NVK. Aborting."
        exit 1
    fi

    local akmod_pkg pkgs_section
    case $BRANCH in
        620)   akmod_pkg="akmod-nvidia";       pkgs_section="nvidia-620" ;;
        580)   akmod_pkg="akmod-nvidia-580xx"; pkgs_section="nvidia-580" ;;
        470xx) akmod_pkg="akmod-nvidia-470xx"; pkgs_section="nvidia-470xx" ;;
    esac

    if [[ $BRANCH == 470xx ]]; then
        err "Kepler/GeForce 600–700 (e.g. GT 710) requires the 470xx driver, which"
        err "is Xorg-only (no GBM/Wayland support) and cannot run Hyprland."
        err "Stay on nouveau/NVK — no proprietary driver install is needed. Aborting."
        exit 1
    fi

    # -------------------------------------------------------- install pkgs
    step "Installing NVIDIA driver packages (${BRANCH})"
    install_pkgs dnf5-plugins dnf-plugins-core
    install_pkg_section "$USER_APPS_DOC" "$pkgs_section"
    if [[ $DRY_RUN != 1 ]] && ! pkg_installed "$akmod_pkg"; then
        die "Required package '${akmod_pkg}' was not installed — check enabled repos."
    fi

    # ---------------------------------------------------------- build kmod
    step "Building NVIDIA kernel module (may take 3–10 minutes)"
    local kver kmod_file waited
    kver=$(uname -r)
    kmod_file=$(find "/usr/lib/modules/${kver}" -name 'nvidia.ko*' 2>/dev/null | head -1 || true)
    if [[ -n $kmod_file ]]; then
        ok "NVIDIA kmod already built for kernel ${kver}: ${kmod_file}"
    elif [[ $DRY_RUN == 1 ]]; then
        info "[dry-run] would run: akmods --force (then wait for nvidia.ko)"
    else
        if command -v akmods &>/dev/null; then
            run akmods --force
        else
            die "akmods command not found — is akmods installed?"
        fi
        waited=0
        while [[ -z $kmod_file && $waited -lt 120 ]]; do
            sleep 10
            waited=$((waited + 10))
            kmod_file=$(find "/usr/lib/modules/${kver}" -name 'nvidia.ko*' 2>/dev/null | head -1 || true)
        done
        [[ -n $kmod_file ]] || die "nvidia.ko was not built for ${kver}. Check: journalctl -u akmods -n 50"
        ok "NVIDIA kmod built: ${kmod_file}"
    fi

    # ------------------------------------------------- kernel parameters
    # Only touch grubby after a successful kmod build so a failed build can
    # never leave nouveau blacklisted with no nvidia module available.
    step "Blacklisting nouveau + enabling nvidia-drm modeset"
    if grep -q 'blacklist=nouveau' /proc/cmdline 2>/dev/null; then
        info "Kernel args already present — skipping grubby."
    else
        run grubby --update-kernel=ALL \
            --args="rd.driver.blacklist=nouveau,nova_core modprobe.blacklist=nouveau,nova_core nvidia-drm.modeset=1"
    fi

    # ---------------------------------- Secure Boot (reminder only, manual)
    step "Secure Boot status (MOK enrollment is MANUAL)"
    local sb_state="unknown" sb_enabled=false
    if command -v mokutil &>/dev/null; then
        sb_state=$(mokutil --sb-state 2>/dev/null || echo "unknown")
    fi
    info "Secure Boot state: ${sb_state}"
    grep -qi 'enabled' <<< "$sb_state" && sb_enabled=true

    local akmods_pub="/etc/pki/akmods/certs/public_key.der"
    if [[ $sb_enabled == true ]]; then
        if [[ ! -s $akmods_pub ]]; then
            warn "akmods signing key not found: ${akmods_pub}"
            info "Generate it manually first:  sudo kmodgenca -a"
        elif mokutil --test-key "$akmods_pub" 2>/dev/null | grep -qi 'already enrolled' \
             || mokutil --list-enrolled 2>/dev/null | grep -q 'akmods@fedora'; then
            ok "akmods MOK key is already enrolled — nothing to do."
        else
            warn "Secure Boot is ON and the akmods key is NOT enrolled."
            info "The driver will NOT load until you enroll it manually:"
            info "   sudo mokutil --import ${akmods_pub}"
            info "   (choose a ONE-TIME password, reboot, then enroll from the blue MOK screen)"
        fi
    else
        info "Secure Boot is OFF (or mokutil unavailable) — no MOK enrollment needed."
    fi

    # ------------------------------------------------------ driver status
    step "Driver status"
    if nvidia_module_loaded; then
        ok "nvidia module is loaded."
        if nvidia_smi_works; then
            ok "nvidia-smi works."
        else
            warn "nvidia-smi is unavailable or failed even though the module is loaded."
        fi
    else
        warn "nvidia module not loaded yet (normal until reboot)."
        info "After rebooting (and enrolling MOK if prompted), verify with:"
        info "   nvidia-smi && modinfo -F signer nvidia"
    fi

    if [[ $sb_enabled == true ]]; then
        info "Secure Boot is ON → do the MANUAL MOK step before rebooting:"
        info "   sudo mokutil --import /etc/pki/akmods/certs/public_key.der"
        info "   then reboot → Enroll MOK → Continue → Yes → password → Reboot"
    else
        info "Reboot before starting a Hyprland session: sudo systemctl reboot"
    fi
    stage_done "NVIDIA driver complete (branch ${BRANCH})"
}

main "$@"
