#!/usr/bin/env bash
# =============================================================================
#  test-prune-logs.sh — non-destructive tests for scripts/maintenance/prune-logs.sh
#
#  Run as your normal user (no sudo, no network, no system changes):
#      bash tests/test-prune-logs.sh
#
#  All temporary fixtures live under one mktemp directory removed on exit.
# =============================================================================
set -euo pipefail

TEST_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/.." && pwd)"
PRUNE="$REPO_ROOT/scripts/maintenance/prune-logs.sh"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/offensive-box-setup-prune-tests.XXXXXX")

cleanup() {
  rm -rf -- "$WORK"
  return 0
}
trap cleanup EXIT

TESTS_PASSED=0
TESTS_FAILED=0

pass() {
  TESTS_PASSED=$((TESTS_PASSED + 1))
  printf 'ok   - %s\n' "$1"
}

fail() {
  TESTS_FAILED=$((TESTS_FAILED + 1))
  printf 'FAIL - %s\n' "$1" >&2
}

section() {
  printf '\n# %s\n' "$1"
}

check_eq() {
  local desc=$1 got=$2 want=$3
  if [[ $got == "$want" ]]; then
    pass "$desc"
  else
    fail "$desc (got: ${got@Q}, want: ${want@Q})"
  fi
}

check_contains() {
  local desc=$1 haystack=$2 needle=$3
  if [[ $haystack == *"$needle"* ]]; then
    pass "$desc"
  else
    fail "$desc (missing: ${needle@Q})"
  fi
}

check_exists() {
  local desc=$1 path=$2
  if [[ -e $path || -L $path ]]; then
    pass "$desc"
  else
    fail "$desc (missing: ${path})"
  fi
}

check_missing() {
  local desc=$1 path=$2
  if [[ ! -e $path && ! -L $path ]]; then
    pass "$desc"
  else
    fail "$desc (still exists: ${path})"
  fi
}

# Create a fixture directory tree with deterministic ages.
make_fixture() {
  local root=$1
  mkdir -p "$root/old" "$root/new" "$root/mid" "$root/empty-dir" "$root/keep/nested"
  : > "$root/old/old.log"
  : > "$root/new/recent.log"
  : > "$root/mid/ten.log"
  : > "$root/keep/nested/keep.log"
  : > "$root/keep/recent-keep.log"
  touch -d '40 days ago' "$root/old/old.log"
  touch -d '1 day ago' "$root/new/recent.log"
  touch -d '12 days ago' "$root/mid/ten.log"
  touch -d '40 days ago' "$root/keep/nested/keep.log"
  touch -d '1 day ago' "$root/keep/recent-keep.log"
}

# ---------------------------------------------------------------------------
section "help and argument validation"

help_out="$("$PRUNE" --help)"
check_contains "help documents dry-run default" "$help_out" "Show what would be deleted (default"
check_contains "help documents --apply" "$help_out" "--apply"
check_contains "help documents --days" "$help_out" "--days N"
check_contains "help documents --log-dir" "$help_out" "--log-dir DIR"

fixture="$WORK/fixture"
make_fixture "$fixture"

if "$PRUNE" --log-dir "$fixture" --days 0 >/dev/null 2>&1; then
  fail "--days 0 is rejected"
else
  pass "--days 0 is rejected"
fi
if "$PRUNE" --log-dir "$fixture" --days abc >/dev/null 2>&1; then
  fail "non-numeric --days is rejected"
else
  pass "non-numeric --days is rejected"
fi
if "$PRUNE" --log-dir "$fixture" --bogus >/dev/null 2>&1; then
  fail "unknown option is rejected"
else
  pass "unknown option is rejected"
fi
if "$PRUNE" --log-dir "$fixture/missing" >/dev/null 2>&1; then
  fail "missing log directory is rejected"
else
  pass "missing log directory is rejected"
fi
if "$PRUNE" --log-dir= >/dev/null 2>&1; then
  fail "empty --log-dir is rejected"
else
  pass "empty --log-dir is rejected"
fi

# ---------------------------------------------------------------------------
section "default dry-run"

# Add non-regular entries: a symlink to an old file outside the log tree,
# and an old FIFO. Neither may be deleted or followed.
outside="$WORK/outside-old.log"
: > "$outside"
touch -d '40 days ago' "$outside"
ln -s "$outside" "$fixture/old/outside-link.log"
mkfifo "$fixture/old/old.fifo"
touch -d '40 days ago' "$fixture/old/old.fifo"

dry_out="$("$PRUNE" --log-dir "$fixture")"
check_contains "default dry-run reports the expired regular file" "$dry_out" "would remove: $fixture/old/old.log"
check_contains "default dry-run reports the summary" "$dry_out" "Dry-run: 2 file(s) older than 30 day(s)"
check_contains "default dry-run reports the 40-day nested file" "$dry_out" "$fixture/keep/nested/keep.log"
if [[ $dry_out != *"outside-link.log"* && $dry_out != *"old.fifo"* ]]; then
  pass "dry-run ignores symlinks and FIFOs"
else
  fail "dry-run ignores symlinks and FIFOs"
fi
check_exists "dry-run leaves old file in place" "$fixture/old/old.log"
check_exists "dry-run leaves nested old file in place" "$fixture/keep/nested/keep.log"
check_exists "dry-run leaves symlink in place" "$fixture/old/outside-link.log"
check_exists "dry-run leaves FIFO in place" "$fixture/old/old.fifo"
check_exists "dry-run leaves recent file in place" "$fixture/new/recent.log"

# ---------------------------------------------------------------------------
section "apply with custom threshold"

apply_out="$("$PRUNE" --apply --days 10 --log-dir "$fixture")"
check_contains "apply removes 40-day root file" "$apply_out" "removed: $fixture/old/old.log"
check_contains "apply removes 40-day nested file" "$apply_out" "removed: $fixture/keep/nested/keep.log"
check_contains "apply removes 12-day file with --days 10" "$apply_out" "removed: $fixture/mid/ten.log"
check_contains "apply reports the pruned count" "$apply_out" "Pruned 3 file(s) older than 10 day(s)"
check_missing "old file deleted" "$fixture/old/old.log"
check_missing "nested old file deleted" "$fixture/keep/nested/keep.log"
check_missing "12-day file deleted at threshold 10" "$fixture/mid/ten.log"
check_exists "recent file kept" "$fixture/new/recent.log"
check_exists "symlink inside log tree kept, not followed" "$fixture/old/outside-link.log"
check_eq "symlink target outside log tree untouched" "$(stat -c '%s' "$outside")" "0"
check_exists "FIFO kept" "$fixture/old/old.fifo"
check_missing "empty subdirectory removed on apply" "$fixture/empty-dir"
check_exists "non-empty directory kept" "$fixture/keep"
check_exists "log root kept" "$fixture"

# Now the 1-day file should be old enough for --days 0? No: --days must be >= 1.
# A second apply with --days 1 must leave the ~1-day-old file (find +1 is >1 day,
# not exactly 1) and remove nothing unless it is older than 24h.
second_out="$("$PRUNE" --apply --days 1 --log-dir "$fixture")"
check_contains "second apply reports zero expired files" "$second_out" "Pruned 0 file(s) older than 1 day(s)"
check_exists "roughly 1-day-old file remains" "$fixture/new/recent.log"

# ---------------------------------------------------------------------------
section "symlinked log directory refusal"

link_dir="$WORK/logs-link"
ln -s "$fixture" "$link_dir"
if link_err="$("$PRUNE" --log-dir "$link_dir" 2>&1)"; then
  fail "symlinked log directory is refused"
else
  check_contains "symlink refusal explains the reason" "$link_err" "refusing symlinked log directory"
fi
check_exists "symlink directory itself untouched" "$link_dir"
check_exists "real log directory contents untouched" "$fixture/new/recent.log"

# A symlinked log directory with an old file inside starts with the link check
# before resolving, so it must never delete through the link.
before_out="$("$PRUNE" --log-dir "$link_dir" 2>&1 || true)"
if [[ $before_out != *"removed:"* ]]; then
  pass "symlink refusal never reports removals"
else
  fail "symlink refusal never reports removals"
fi

# ---------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
(( TESTS_FAILED == 0 ))
