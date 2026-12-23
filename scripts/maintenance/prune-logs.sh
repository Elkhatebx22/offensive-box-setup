#!/usr/bin/env bash
# =============================================================================
#  scripts/maintenance/prune-logs.sh — dry-run-first retention helper for the
#  repository's gitignored logs/ directory.
#
#  Default: dry-run, threshold 30 days.
#  Safety: refuses symlinked log directories, never follows symlinks below the
#  log directory, deletes regular files only, never removes the root itself.
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

APPLY=0
DAYS=30
LOG_DIR="$REPO_ROOT/logs"

usage() {
  cat <<'EOF'
Usage: scripts/maintenance/prune-logs.sh [options]

Delete repository runtime logs older than a retention threshold.

Options:
  --dry-run          Show what would be deleted (default; changes nothing).
  --apply            Delete expired regular log files and empty subdirectories.
  --days N           Retention threshold in days (default: 30; must be >= 1).
  --log-dir DIR      Inspect DIR instead of the repository logs/ directory.
  -h, --help         Show this help.

Notes:
  - The log directory must be a real directory, not a symlink.
  - Symlinks, FIFOs, and other non-regular entries are never deleted or followed.
  - The log directory itself is retained; only its contents are pruned.
EOF
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

while (($# > 0)); do
  case "$1" in
    --dry-run)
      APPLY=0
      shift
      ;;
    --apply)
      APPLY=1
      shift
      ;;
    --days)
      [[ $# -ge 2 ]] || die "--days requires a value"
      DAYS="$2"
      shift 2
      ;;
    --days=*)
      DAYS="${1#*=}"
      shift
      ;;
    --log-dir)
      [[ $# -ge 2 ]] || die "--log-dir requires a directory"
      LOG_DIR="$2"
      shift 2
      ;;
    --log-dir=*)
      LOG_DIR="${1#*=}"
      shift
      ;;
    -h|--help|help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      die "unknown argument: $1"
      ;;
  esac
done

[[ $DAYS =~ ^[0-9]+$ && $DAYS -ge 1 ]] || die "--days must be a positive integer"

[[ -n $LOG_DIR ]] || die "empty log directory"
if [[ -L $LOG_DIR ]]; then
  die "refusing symlinked log directory: $LOG_DIR"
fi
[[ -d $LOG_DIR ]] || die "log directory does not exist: $LOG_DIR"
[[ -r $LOG_DIR && -w $LOG_DIR ]] || die "log directory is not readable/writable: $LOG_DIR"

# Resolve a canonical path without requiring realpath -e on every entry.
resolved="$(cd -P -- "$LOG_DIR" && pwd)"
[[ $resolved != "/" ]] || die "refusing to prune /"

count=0
while IFS= read -r -d '' file; do
  count=$((count + 1))
  if (( APPLY )); then
    rm -f -- "$file"
    printf 'removed: %s\n' "$file"
  else
    printf 'would remove: %s\n' "$file"
  fi
done < <(find -P "$resolved" -type f -mtime +"$DAYS" -print0 2>/dev/null | LC_ALL=C sort -z)

if (( APPLY )); then
  find -P "$resolved" -mindepth 1 -depth -type d -empty -delete 2>/dev/null || true
  printf 'Pruned %d file(s) older than %d day(s) from %s\n' "$count" "$DAYS" "$resolved"
else
  printf 'Dry-run: %d file(s) older than %d day(s) in %s (use --apply to delete)\n' \
    "$count" "$DAYS" "$resolved"
fi
