#!/usr/bin/env bash
# =============================================================================
#  03-dev.sh (GNOME edition)
#  Dev toolchain — core [dev], optional Java/Maven [dev-optional],
#  optional native Frappe/LMS stack [dev-lms] from manifests/fedora-user-apps.ini.
# =============================================================================
set -euo pipefail

# shellcheck disable=SC2034  # read by sourced lib helpers
DRY_RUN=0
WITH_OPTIONAL=0
WITH_LMS=0

usage() {
    cat <<EOF
Usage: sudo $0 [--optional] [--lms] [--dry-run]
  --optional  Also install optional dev packages from manifests/fedora-user-apps.ini
              [dev-optional]: Java 25 and Maven.
  --lms       Also install the native Frappe/LMS stack from manifests/fedora-user-apps.ini
              [dev-lms]: MariaDB, Valkey (Redis-compatible) and Python/build
              development libraries; enables mariadb and valkey services.
  --dry-run   Show what would be done without changing the system.
EOF
}

# shellcheck disable=SC2034  # DRY_RUN is read by sourced lib helpers
while (($#)); do
    case $1 in
        --optional) WITH_OPTIONAL=1 ;;
        --lms)      WITH_LMS=1 ;;
        --dry-run)  DRY_RUN=1 ;;
        -h|--help)  usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
    shift
done

# shellcheck source=../../lib/fedora/common.sh
source "$(dirname "$(readlink -f "$0")")/../../lib/fedora/common.sh"

main() {
    stage_init "GNOME Stage 03 — Development toolchain"

    require_pkg_file "$SYS_APPS_FILE"
    local -a dev_pkgs=()
    mapfile -t dev_pkgs < <(
        read_pkg_section "$SYS_APPS_FILE" dev
        if (( WITH_OPTIONAL )); then
            read_pkg_section "$SYS_APPS_FILE" dev-optional
        fi
    )
    mapfile -t dev_pkgs < <(printf '%s\n' "${dev_pkgs[@]}" | awk 'NF && !seen[$0]++')
    (( ${#dev_pkgs[@]} )) || die "No dev packages found in $SYS_APPS_FILE"

    if (( WITH_OPTIONAL )); then
        # Java fallback: if java-25 is unavailable, use java-latest.
        if printf '%s\n' "${dev_pkgs[@]}" | grep -qx 'java-25-openjdk-devel' \
           && ! pkg_available java-25-openjdk-devel; then
            warn "java-25-openjdk-devel not available — using java-latest-openjdk-devel."
            local -a tmp=() j
            for j in "${dev_pkgs[@]}"; do
                if [[ $j == java-25-openjdk-devel ]]; then
                    j=java-latest-openjdk-devel
                fi
                tmp+=("$j")
            done
            dev_pkgs=("${tmp[@]}")
        fi
    fi

    step "Installing dev packages (${#dev_pkgs[@]} unique)"
    install_pkgs --no-weak-deps "${dev_pkgs[@]}"

    if (( WITH_LMS )); then
        step "Installing native Frappe/LMS stack"
        install_pkg_section "$SYS_APPS_FILE" dev-lms --no-weak-deps
        step "Services for Frappe/LMS (MariaDB + Valkey/Redis)"
        enable_service_now mariadb
        enable_service_now valkey
        info "LMS files/scripts/snapshot restore is manual — see README migration map."
    fi

    stage_done "Stage 03 complete"
}

main "$@"
