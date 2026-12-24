#!/usr/bin/env bash
# =============================================================================
#  audit-apps.sh — read-only audit of installed apps vs Fedora setup manifests
#
#  Compares what is installed on this machine against the package lists and
#  installers in manifests/fedora-user-apps.ini, manifests/fedora-pentest.ini,
#  and manifests/fedora-local-apps.ini, and reports:
#    - installed desktop RPM apps not declared in any manifest/script
#    - user-installed RPM packages (dnf5 history) not declared in manifests/scripts
#    - installed Flatpak apps not declared in [flatpak]
#    - unmanaged user-local apps (desktop entries, AppImages, ~/.local/opt,
#      /opt, ~/.local/bin tools)
#    - declared core packages missing from the machine
#    - declared pentest [external] tools missing from ~/.local/bin
#    - optional/add-on manifest sections that are not installed
#
#  Read-only: no root, no network, no writes, no log files.
#
#  Usage: ./scripts/fedora/audit-apps.sh [--strict] [--no-flatpak]
#                                         [--no-local] [--verbose]
# =============================================================================
set -euo pipefail

_AUDIT_SOURCE="${BASH_SOURCE[0]}"
ROOT_DIR="$(cd "$(dirname "$(readlink -f "$_AUDIT_SOURCE")")/../.." && pwd)"
# shellcheck source=../../lib/fedora/common.sh
source "$ROOT_DIR/lib/fedora/common.sh"
# shellcheck source=../../lib/fedora/audit.sh
source "$ROOT_DIR/lib/fedora/audit.sh"

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
