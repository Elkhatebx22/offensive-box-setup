#!/usr/bin/env bash
# VPS hunting server installer entrypoint.
set -Eeuo pipefail
umask 027

_src="${BASH_SOURCE[0]}"
if [[ "$_src" == */* ]]; then
  _dir="${_src%/*}"
else
  _dir="."
fi
SCRIPT_DIR="$(cd "$_dir" && pwd)"
if [[ -f "$SCRIPT_DIR/lib/vps/common.sh" && -f "$SCRIPT_DIR/manifests/vps-hunting-server.ini" ]]; then
  ROOT_DIR="$SCRIPT_DIR"
elif [[ -f "$SCRIPT_DIR/../lib/vps/common.sh" && -f "$SCRIPT_DIR/../manifests/vps-hunting-server.ini" ]]; then
  ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
else
  printf 'ERROR: cannot locate repository root from %s\n' "$_dir" >&2
  exit 1
fi
unset BASH_ENV ENV CDPATH LD_PRELOAD LD_LIBRARY_PATH LD_AUDIT
# shellcheck source=../lib/vps/common.sh
# shellcheck disable=SC1091
source "$ROOT_DIR/lib/vps/common.sh"

if [[ ${EUID:-$(id -u)} -eq 0 ]] && [[ "$(stat -c '%u' "$SCRIPT_DIR/install-vps.sh" 2>/dev/null || echo 0)" != "0" ]]; then
  warn "Repository is not root-owned; verify trust in $SCRIPT_DIR before installing."
fi

ALL_STAGES=(update bootstrap recon http fuzz vuln python wordlists verify)
STAGES=()
ONLY=""
YES=0
DO_VERIFY=0
DO_LIST=0

usage() {
  cat <<EOF
Usage: $0 [OPTIONS]

Provision an offensive-security toolset on Debian/Ubuntu VPS hosts.
Tools are pinned in the vps-hunting-server manifest block of
manifests/vps-hunting-server.ini, built as user 'hunter', and installed under
/usr/local/bin. Run tools as the 'hunter' user (or via sudo -iu hunter).

Options:
  --dry-run        Show planned actions without changing the system
  --yes, -y        Non-interactive mode (no confirmation prompt)
  --only LIST      Run comma-separated stages only
                   (update,bootstrap,recon,http,fuzz,vuln,python,wordlists,verify)
  --verify         Run verification only (does not require root)
  --force          Reinstall tools even when the pinned stamp matches
  --list           List stages and pinned tools, then exit
  -h, --help       Show this help

Examples:
  ./scripts/install-vps.sh --list
  ./scripts/install-vps.sh --dry-run --yes
  sudo ./scripts/install-vps.sh --yes --only update
  sudo ./scripts/install-vps.sh --yes --only bootstrap,recon,http
  ./scripts/install-vps.sh --verify
  sudo -iu hunter /var/lib/vps-hunting/installer/install-vps.sh --verify
  sudo ./scripts/install-vps.sh --yes --force --only python
EOF
}

stage_script() {
  case "$1" in
    update) printf '00-update.sh\n' ;;
    bootstrap) printf '00-bootstrap.sh\n' ;;
    recon) printf '10-recon.sh\n' ;;
    http) printf '20-http.sh\n' ;;
    fuzz) printf '30-fuzz.sh\n' ;;
    vuln) printf '40-vuln.sh\n' ;;
    python) printf '50-python.sh\n' ;;
    wordlists) printf '60-wordlists.sh\n' ;;
    verify) printf '90-verify.sh\n' ;;
    *) die "unknown stage: $1" ;;
  esac
}

list_all() {
  printf 'Stages:\n'
  local stage
  for stage in "${ALL_STAGES[@]}"; do
    printf '  %-10s scripts/vps/%s\n' "$stage" "$(stage_script "$stage")"
  done
  printf '\nTools:\n'
  manifest_lines | awk -F'\t' '!/^#/ && NF == 9 {
    printf "  %-14s %-6s %-10s %s\n", $1, $2, $7, $3
  }'
}

while (($#)); do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    -y|--yes) YES=1 ;;
    --force) FORCE=1 ;;
    --only)
      [[ $# -ge 2 ]] || die "--only requires a comma-separated stage list"
      ONLY="$2"
      shift
      ;;
    --only=*) ONLY="${1#*=}" ;;
    --verify) DO_VERIFY=1 ;;
    --list) DO_LIST=1 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
  shift
done

if (( DO_LIST )); then
  list_all
  exit 0
fi

if (( DO_VERIFY )); then
  STAGES=(verify)
elif [[ -n "$ONLY" ]]; then
  ONLY="${ONLY// /}"
  [[ -n "$ONLY" ]] || die "--only requires a non-empty stage list"
  IFS=',' read -r -a STAGES <<< "$ONLY"
  for stage in "${STAGES[@]}"; do
    valid=0
    for known in "${ALL_STAGES[@]}"; do
      [[ "$stage" == "$known" ]] && valid=1
    done
    (( valid )) || die "unknown stage '$stage' (valid: ${ALL_STAGES[*]})"
  done
else
  STAGES=("${ALL_STAGES[@]}")
fi

if (( ! DRY_RUN )); then
  for stage in "${STAGES[@]}"; do
    if [[ "$stage" != "verify" ]]; then
      need_root
      break
    fi
  done
fi

RUN_ID="$(date +%Y%m%d-%H%M%S)"
STAGE_NAME="install"
export RUN_ID DRY_RUN FORCE STAGE_NAME

printf '\nVPS hunting-server installer\n'
log "stages: ${STAGES[*]}"
log "dry-run: $DRY_RUN  force: $FORCE"
log "prefix: $VPS_HUNT_PREFIX"

VERIFY_ONLY=0
if (( ${#STAGES[@]} == 1 )) && [[ "${STAGES[0]}" == "verify" ]]; then
  VERIFY_ONLY=1
fi

if (( VERIFY_ONLY )) && [[ ${EUID:-$(id -u)} -eq 0 ]]; then
  die "--verify must run as an unprivileged user (for example: sudo -iu $HUNTER_USER /var/lib/vps-hunting/installer/install-vps.sh --verify)"
fi

if (( ! YES && ! DRY_RUN && ! VERIFY_ONLY )); then
  if [[ ! -t 0 ]]; then
    die "Non-interactive shell: re-run with --yes."
  fi
  printf 'Proceed with install? [y/N]: '
  read -r reply || reply=""
  reply=${reply#"${reply%%[![:space:]]*}"}
  reply=${reply%"${reply##*[![:space:]]}"}
  if [[ ! "$reply" =~ ^[Yy]([Ee][Ss])?$ ]]; then
    printf 'Cancelled: no changes were made.\n'
    exit 1
  fi
fi

if [[ ${EUID:-$(id -u)} -eq 0 ]] && (( ! DRY_RUN )); then
  stage_verify_snapshot "$ROOT_DIR"
fi

run_verify_stage_as_hunter() {
  local script="$1"
  id -u "$HUNTER_USER" >/dev/null 2>&1 || die "runtime user '$HUNTER_USER' not found; run the bootstrap stage first"
  [[ -f "$script" && ! -L "$script" ]] || die "verify script not found or is a symlink: $script"
  runuser -u "$HUNTER_USER" -- env -i \
    "HOME=$HUNTER_HOME" \
    "USER=$HUNTER_USER" \
    "LOGNAME=$HUNTER_USER" \
    "SHELL=/bin/bash" \
    "PATH=$BIN_DIR:/usr/local/go/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin" \
    "LANG=C.UTF-8" \
    "LC_ALL=C.UTF-8" \
    "TMPDIR=$HUNTER_TMP" \
    "RUN_ID=$RUN_ID" \
    "STAGE_NAME=verify" \
    "DRY_RUN=$DRY_RUN" \
    "FORCE=$FORCE" \
    "VPS_HUNT_LOG_REDIRECT=0" \
    bash --noprofile --norc "$script"
}

for stage in "${STAGES[@]}"; do
  script="$ROOT_DIR/scripts/vps/$(stage_script "$stage")"
  [[ -f "$script" ]] || die "stage script not found: $script"
  stage_log_dir="$(ensure_log_dir "$stage")"
  stage_log="$stage_log_dir/$RUN_ID.log"
  [[ -L "$stage_log" ]] && die "refusing symlinked stage log: $stage_log"
  if [[ -e "$stage_log" && ! -f "$stage_log" ]]; then
    die "refusing non-regular stage log: $stage_log"
  fi
  log "stage: $stage"
  if [[ "$stage" == "verify" && ${EUID:-$(id -u)} -eq 0 ]] && (( ! DRY_RUN )); then
    verify_script="$VPS_SNAPSHOT_DIR/scripts/vps/90-verify.sh"
    [[ -f "$verify_script" && ! -L "$verify_script" ]] || die "verify snapshot missing: $verify_script"
    if ! run_verify_stage_as_hunter "$verify_script" 2>&1 | (umask 077; exec tee -a -- "$stage_log"); then
      die "stage '$stage' failed (see $stage_log)"
    fi
  elif ! VPS_HUNT_LOG_REDIRECT=0 bash --noprofile --norc "$script" 2>&1 \
    | (umask 077; exec tee -a -- "$stage_log"); then
    die "stage '$stage' failed (see $stage_log)"
  fi
done

log "completed: ${STAGES[*]}"
log "logs: $(log_base_dir)"
