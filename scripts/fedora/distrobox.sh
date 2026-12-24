#!/usr/bin/env bash
# =============================================================================
#  distrobox.sh  (OPTIONAL, run as your normal user — no sudo!)
#  Creates/maintains a Debian or Ubuntu Distrobox container on Fedora 45 and
#  installs apt packages listed in manifests/fedora-distrobox.ini.
#
#  - requires the Fedora `distrobox` + `podman` packages (manifests [dev])
#  - default container: debian (image debian:13), name "debian"
#  - apt package lists: manifests/fedora-distrobox.ini [debian] / [ubuntu]
#  - --package adds extra apt package names for this run
#  - --export-app runs distrobox-export --app inside the container
#  - container creation is skipped when the named container already exists
#    (pass --recreate to delete and rebuild it)
#
#  Usage: ./scripts/fedora/distrobox.sh [options]
# =============================================================================
set -euo pipefail

# shellcheck disable=SC2034  # read by sourced lib helpers
EDITION="distrobox"
# shellcheck disable=SC2034  # read by sourced lib helpers
SCRIPT_NAME="distrobox"
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
DISTROBOX_MANIFEST="${FEDORA_DISTROBOX_MANIFEST:-$ROOT_DIR/manifests/fedora-distrobox.ini}"
DRY_RUN=0
DISTRO="debian"
CONTAINER_NAME=""
CONTAINER_IMAGE=""
RECREATE=0
declare -a EXTRA_PACKAGES=()
declare -a EXPORT_APPS=()

usage() {
    cat <<EOF
Usage: ./scripts/fedora/${0##*/} [options]
  --distro debian|ubuntu   Container distro (default: debian; image debian:13
                           or ubuntu:24.04).
  --name NAME              Container name (default: same as --distro).
  --image IMAGE            Override the container image reference.
  --package PKG            Extra apt package to install inside the container
                           (repeatable). Manifest entries are also installed.
  --export-app APP         Export a desktop app from the container to the host
                           launcher via distrobox-export --app (repeatable).
  --recreate               Remove an existing container and recreate it
                           (destroys files installed inside that container).
  --dry-run                Show what would be done without changing anything.
  -h, --help               Show this help.

Run as your normal user (no sudo). Requires the Fedora distrobox and podman
packages (installed by the base [dev] stage).

Package lists live in manifests/fedora-distrobox.ini under [debian]/[ubuntu].
The container shares your home directory; apt packages install inside it only.
Examples:
  ./scripts/fedora/distrobox.sh
  ./scripts/fedora/distrobox.sh --distro ubuntu --name ubuntu --package gimp
  ./scripts/fedora/distrobox.sh --export-app org.gnome.gedit
  ./scripts/fedora/distrobox.sh --recreate
EOF
}

while (($#)); do
    case $1 in
        --distro)
            [[ $# -ge 2 ]] || { echo "Missing argument for --distro" >&2; usage >&2; exit 1; }
            DISTRO=$2
            shift 2
            ;;
        --distro=*) DISTRO=${1#*=}; shift ;;
        --name)
            [[ $# -ge 2 ]] || { echo "Missing argument for --name" >&2; usage >&2; exit 1; }
            CONTAINER_NAME=$2
            shift 2
            ;;
        --name=*) CONTAINER_NAME=${1#*=}; shift ;;
        --image)
            [[ $# -ge 2 ]] || { echo "Missing argument for --image" >&2; usage >&2; exit 1; }
            CONTAINER_IMAGE=$2
            shift 2
            ;;
        --image=*) CONTAINER_IMAGE=${1#*=}; shift ;;
        --package)
            [[ $# -ge 2 ]] || { echo "Missing argument for --package" >&2; usage >&2; exit 1; }
            EXTRA_PACKAGES+=("$2")
            shift 2
            ;;
        --package=*) EXTRA_PACKAGES+=("${1#*=}"); shift ;;
        --export-app)
            [[ $# -ge 2 ]] || { echo "Missing argument for --export-app" >&2; usage >&2; exit 1; }
            EXPORT_APPS+=("$2")
            shift 2
            ;;
        --export-app=*) EXPORT_APPS+=("${1#*=}"); shift ;;
        --recreate) RECREATE=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

case "$DISTRO" in
    debian) DEFAULT_IMAGE="debian:13" ;;
    ubuntu) DEFAULT_IMAGE="ubuntu:24.04" ;;
    *) echo "Unsupported --distro: ${DISTRO} (use debian or ubuntu)" >&2; usage >&2; exit 1 ;;
esac
CONTAINER_NAME=${CONTAINER_NAME:-$DISTRO}
CONTAINER_IMAGE=${CONTAINER_IMAGE:-$DEFAULT_IMAGE}

# shellcheck source=../../lib/fedora/common.sh
source "$SCRIPT_DIR/../../lib/fedora/common.sh"

user_stage_init "Fedora 45 Distrobox — ${DISTRO} container (${CONTAINER_NAME})"

if ! command -v distrobox >/dev/null 2>&1; then
    die "distrobox is not installed. Install it with: sudo dnf install -y distrobox (or run scripts/fedora/03-dev.sh)."
fi
if ! command -v podman >/dev/null 2>&1; then
    die "podman is not installed. Install it with: sudo dnf install -y podman (or run scripts/fedora/03-dev.sh)."
fi
if (( DRY_RUN == 0 )) && ! podman info >/dev/null 2>&1; then
    die "Rootless Podman is not working. Run 'podman info' for details. If it reports a storage database configuration mismatch, fix the stale home paths in ~/.local/share/containers/storage/db.sql (back it up first)."
fi

declare -a manifest_packages=()
if [[ -f $DISTROBOX_MANIFEST ]]; then
    mapfile -t manifest_packages < <(read_pkg_section "$DISTROBOX_MANIFEST" "$DISTRO")
else
    warn "Distrobox manifest not found: ${DISTROBOX_MANIFEST} — skipping manifest packages."
fi

declare -a packages=()
declare -A seen_packages=()
for pkg in "${manifest_packages[@]}" "${EXTRA_PACKAGES[@]}"; do
    [[ -z $pkg ]] && continue
    [[ -n ${seen_packages[$pkg]:-} ]] && continue
    seen_packages["$pkg"]=1
    packages+=("$pkg")
done

container_exists() {
    command -v podman >/dev/null 2>&1 || return 1
    podman ps -a --format '{{.Names}}' 2>/dev/null | grep -Fxq -- "$CONTAINER_NAME"
}

exists=0
if container_exists; then
    exists=1
fi

if (( exists && RECREATE )); then
    step "Recreating Distrobox container: ${CONTAINER_NAME}"
    run distrobox rm --force "$CONTAINER_NAME"
    exists=0
fi

if (( exists )); then
    ok "Using existing Distrobox container: ${CONTAINER_NAME}"
else
    step "Creating Distrobox container: ${CONTAINER_NAME} (${CONTAINER_IMAGE})"
    run distrobox create --name "$CONTAINER_NAME" --image "$CONTAINER_IMAGE" --yes
fi

if (( ${#packages[@]} > 0 )); then
    step "Installing ${DISTRO} packages inside ${CONTAINER_NAME}: ${packages[*]}"
    run distrobox enter --name "$CONTAINER_NAME" -- sudo apt-get update
    run distrobox enter --name "$CONTAINER_NAME" -- \
        sudo env DEBIAN_FRONTEND=noninteractive \
        apt-get install -y --no-install-recommends "${packages[@]}"
else
    info "No apt packages configured in [${DISTRO}] of ${DISTROBOX_MANIFEST} (use --package PKG to add one)."
fi

if (( ${#EXPORT_APPS[@]} > 0 )); then
    step "Exporting desktop apps from ${CONTAINER_NAME}"
    for app in "${EXPORT_APPS[@]}"; do
        run distrobox enter --name "$CONTAINER_NAME" -- distrobox-export --app "$app"
    done
fi

if (( DRY_RUN )); then
    banner "Dry run complete — no changes made"
    info "Log: $CURRENT_LOG"
    exit 0
fi

stage_done "Distrobox container ${CONTAINER_NAME} ready"
echo "  • Enter:          distrobox enter ${CONTAINER_NAME}"
echo "  • Install apps:   add apt packages to manifests/fedora-distrobox.ini [${DISTRO}] and re-run"
echo "  • Export GUI app: distrobox enter ${CONTAINER_NAME} -- distrobox-export --app <app>"
echo "  • Export CLI:     distrobox enter ${CONTAINER_NAME} -- distrobox-export --bin /usr/bin/<cmd>"
echo "  • Verify list:    distrobox list"
