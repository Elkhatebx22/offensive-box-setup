#!/usr/bin/env bash
# =============================================================================
#  test-vps-libs.sh — non-destructive tests for lib/vps helpers
#
#  Run as your normal user (no sudo, no network, no system changes):
#      bash tests/test-vps-libs.sh
#
#  All temporary state lives under one mktemp directory removed on exit.
# =============================================================================
set -euo pipefail

TEST_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/offensive-box-setup-vps-tests.XXXXXX")

# Load the VPS helper entrypoint (it validates the repo manifest and locks).
# shellcheck source=../lib/vps/common.sh
source "$REPO_ROOT/lib/vps/common.sh"
register_temp_path "$WORK"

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

succeeds() {
  local desc=$1
  shift
  if ( "$@" ) >/dev/null 2>&1; then
    pass "$desc"
  else
    fail "$desc"
  fi
}

fails() {
  local desc=$1
  shift
  if ( "$@" ) >/dev/null 2>&1; then
    fail "$desc"
  else
    pass "$desc"
  fi
}

# ---------------------------------------------------------------------------
section "manifest parsing"

if manifest_lines | awk -F'\t' '$1 == "subfinder" && $2 == "go" { found=1 } END { exit !found }'; then
  pass "manifest_lines parses pinned VPS tool rows"
else
  fail "manifest_lines parses pinned VPS tool rows"
fi
if list_apt_packages | grep -qx 'jq'; then
  pass "list_apt_packages returns apt package names"
else
  fail "list_apt_packages returns apt package names"
fi
if list_apt_packages | grep -q $'\t'; then
  fail "list_apt_packages excludes pinned tool rows"
else
  pass "list_apt_packages excludes pinned tool rows"
fi

fixture_ini="$WORK/manifest.ini"
cat > "$fixture_ini" <<'EOF'
# manifest comment
[section]
alpha
EOF
check_eq "manifest_lines parses a plain manifest file" \
  "$(manifest_lines "$fixture_ini")" "# manifest comment"$'\n'"[section]"$'\n'"alpha"
fails "manifest_lines rejects a missing manifest file" \
  manifest_lines "$WORK/missing.ini"
ln -s "$fixture_ini" "$fixture_ini.link"
fails "manifest_lines rejects a symlinked manifest file" \
  manifest_lines "$fixture_ini.link"

# ---------------------------------------------------------------------------
section "lock validation"

py_lock="$PY_LOCK_DIR/arjun.txt"
arjun_pkg="$(awk '/^[A-Za-z0-9][A-Za-z0-9._-]*==/{split($1, a, "=="); print a[1]; exit}' "$py_lock")"
arjun_ver="$(awk '/^[A-Za-z0-9][A-Za-z0-9._-]*==/{split($1, a, "=="); print a[2]; exit}' "$py_lock")"
succeeds "validate_python_lock accepts a pinned repo lock" \
  validate_python_lock "$py_lock" "$arjun_pkg" "$arjun_ver"
fails "validate_python_lock rejects a wrong expected version" \
  validate_python_lock "$py_lock" "$arjun_pkg" "0.0.0"

py_bad_nohash="$WORK/bad-nohash.txt"
printf 'demo==1.0.0\n' > "$py_bad_nohash"
fails "validate_python_lock rejects a package without hashes" \
  validate_python_lock "$py_bad_nohash"
py_bad_dup="$WORK/bad-dup.txt"
{
  printf 'demo==1.0.0 \\\n'
  printf '  --hash=sha256:%064d\n' 0
  printf 'demo==1.0.1 \\\n'
  printf '  --hash=sha256:%064d\n' 0
} > "$py_bad_dup"
fails "validate_python_lock rejects duplicate packages" \
  validate_python_lock "$py_bad_dup"
py_bad_crlf="$WORK/bad-crlf.txt"
printf 'demo==1.0.0 \\\r\n  --hash=sha256:%064d\r\n' 0 > "$py_bad_crlf"
fails "validate_python_lock rejects CR characters" \
  validate_python_lock "$py_bad_crlf"
ln -s "$py_lock" "$WORK/link-lock.txt"
fails "validate_python_lock rejects symlinked lock files" \
  validate_python_lock "$WORK/link-lock.txt"

gem_lock="$RB_LOCK_DIR/wpscan.txt"
gem_name="$(awk '!/^#/ && NF {print $1; exit}' "$gem_lock")"
gem_ver="$(awk '!/^#/ && NF {print $2; exit}' "$gem_lock")"
succeeds "validate_gem_lock accepts a pinned repo lock" \
  validate_gem_lock "$gem_lock" "$gem_name" "$gem_ver"
fails "validate_gem_lock rejects a wrong expected version" \
  validate_gem_lock "$gem_lock" "$gem_name" "0.0.0"
gem_bad="$WORK/bad-gem.txt"
printf 'demo 1.0.0 not-a-sha256\n' > "$gem_bad"
fails "validate_gem_lock rejects a malformed sha256" \
  validate_gem_lock "$gem_bad"
gem_extra="$WORK/bad-gem-extra.txt"
printf 'demo 1.0.0 %064d extra\n' 0 > "$gem_extra"
fails "validate_gem_lock rejects unexpected fields" \
  validate_gem_lock "$gem_extra"

# ---------------------------------------------------------------------------
section "stamp and hash helpers"

hash_file="$WORK/hash.txt"
printf 'hash me\n' > "$hash_file"
hash_sha="$(sha256sum "$hash_file" | awk '{print $1}')"
check_eq "file_sha256 returns the file digest" "$(file_sha256 "$hash_file")" "$hash_sha"
ln -s "$hash_file" "$hash_file.link"
fails "file_sha256 rejects symlinked files" \
  file_sha256 "$hash_file.link"

check_eq "tool_stamp_key builds a Go stamp key" \
  "$(tool_stamp_key go github.com/example/demo v1.2.3 demo)" \
  "go|github.com/example/demo@v1.2.3"
check_eq "tool_stamp_key adds the nuclei wrapper marker" \
  "$(tool_stamp_key go github.com/projectdiscovery/nuclei v3.11.1 nuclei)" \
  "go|github.com/projectdiscovery/nuclei@v3.11.1|wrapper:1"
check_eq "tool_stamp_key builds a pipx stamp key with lock hash" \
  "$(tool_stamp_key pipx "$arjun_pkg" "$arjun_ver" arjun)" \
  "pipx|${arjun_pkg}==${arjun_ver}|lock:$(file_sha256 "$py_lock")"
check_eq "tool_stamp_key builds a gem stamp key with lock hash" \
  "$(tool_stamp_key gem "$gem_name" "$gem_ver" wpscan)" \
  "gem|${gem_name}@${gem_ver}|lock:$(file_sha256 "$gem_lock")"
fails "tool_stamp_key rejects an unknown tool type" \
  tool_stamp_key cargo demo v1.0.0 demo

if assetnote_stamp_key | grep -q '^assetnote|'; then
  pass "assetnote_stamp_key includes manifest pins"
else
  fail "assetnote_stamp_key includes manifest pins"
fi

# ---------------------------------------------------------------------------
section "archive extraction safety"

python3 - "$WORK" <<'PY'
import io
import sys
import tarfile

work = sys.argv[1]


def add(tf, name, data=None, symlink=None):
    info = tarfile.TarInfo(name)
    if symlink is not None:
        info.type = tarfile.SYMTYPE
        info.linkname = symlink
        tf.addfile(info)
    else:
        content = data if data is not None else b"hello\n"
        info.size = len(content)
        tf.addfile(info, io.BytesIO(content))


with tarfile.open(f"{work}/safe.tar.gz", "w:gz") as tf:
    add(tf, "pkg/file.txt")
with tarfile.open(f"{work}/traversal.tar.gz", "w:gz") as tf:
    add(tf, "../escape.txt")
with tarfile.open(f"{work}/absolute.tar.gz", "w:gz") as tf:
    add(tf, "/etc/escape.txt")
with tarfile.open(f"{work}/symlink.tar.gz", "w:gz") as tf:
    add(tf, "pkg/link", symlink="../../outside")
PY
mkdir -p "$WORK/extract-safe"
succeeds "extract_tar_safe extracts a safe archive" \
  extract_tar_safe "$WORK/safe.tar.gz" "$WORK/extract-safe" 1
check_eq "extract_tar_safe writes extracted content" \
  "$(cat "$WORK/extract-safe/file.txt")" "hello"
for bad in traversal absolute symlink; do
  mkdir -p "$WORK/extract-$bad"
  fails "extract_tar_safe rejects $bad archives" \
    extract_tar_safe "$WORK/$bad.tar.gz" "$WORK/extract-$bad" 1
done

# ---------------------------------------------------------------------------
section "verification snapshot"

succeeds "validate_snapshot_sources accepts the repository layout" \
  validate_snapshot_sources "$REPO_ROOT"

mapfile -t snap_files < <(snapshot_manifest_files "$REPO_ROOT")
for required in install-vps.sh manifests/vps-hunting-server.ini scripts/vps/90-verify.sh \
  lib/vps/common.sh lib/vps/snapshot.sh lib/vps/tools.sh; do
  if printf '%s\n' "${snap_files[@]}" | grep -qxF "$required"; then
    pass "snapshot_manifest_files includes $required"
  else
    fail "snapshot_manifest_files includes $required"
  fi
done
if printf '%s\n' "${snap_files[@]}" | grep -q '^locks/python/.*\.txt$' \
  && printf '%s\n' "${snap_files[@]}" | grep -q '^locks/ruby/.*\.txt$'; then
  pass "snapshot_manifest_files includes Python and Ruby locks"
else
  fail "snapshot_manifest_files includes Python and Ruby locks"
fi

make_snapshot_fixture() {
  local dir=$1
  mkdir -p "$dir/lib/vps" "$dir/scripts/vps" "$dir/manifests" "$dir/locks/python" "$dir/locks/ruby"
  cp "$REPO_ROOT/scripts/install-vps.sh" "$dir/scripts/"
  cp "$REPO_ROOT/manifests/vps-hunting-server.ini" "$dir/manifests/"
  cp "$REPO_ROOT"/lib/vps/*.sh "$dir/lib/vps/"
  cp "$REPO_ROOT/scripts/vps/90-verify.sh" "$dir/scripts/vps/"
  cp "$REPO_ROOT"/locks/python/*.txt "$dir/locks/python/"
  cp "$REPO_ROOT"/locks/ruby/*.txt "$dir/locks/ruby/"
}

snap_good="$WORK/snapshot-good"
make_snapshot_fixture "$snap_good"
succeeds "validate_snapshot_sources accepts a complete fixture" \
  validate_snapshot_sources "$snap_good"

snap_missing_verify="$WORK/snapshot-missing-verify"
make_snapshot_fixture "$snap_missing_verify"
rm -f "$snap_missing_verify/scripts/vps/90-verify.sh"
fails "validate_snapshot_sources rejects a missing verify script" \
  validate_snapshot_sources "$snap_missing_verify"

snap_missing_module="$WORK/snapshot-missing-module"
make_snapshot_fixture "$snap_missing_module"
rm -f "$snap_missing_module/lib/vps/tools.sh"
fails "validate_snapshot_sources rejects a missing lib/vps module" \
  validate_snapshot_sources "$snap_missing_module"

snap_symlink_manifest="$WORK/snapshot-symlink-manifest"
make_snapshot_fixture "$snap_symlink_manifest"
rm -f "$snap_symlink_manifest/manifests/vps-hunting-server.ini"
ln -s "$REPO_ROOT/manifests/vps-hunting-server.ini" "$snap_symlink_manifest/manifests/vps-hunting-server.ini"
fails "validate_snapshot_sources rejects a symlinked manifest" \
  validate_snapshot_sources "$snap_symlink_manifest"

snap_symlink_lib="$WORK/snapshot-symlink-lib"
make_snapshot_fixture "$snap_symlink_lib"
rm -f "$snap_symlink_lib/lib/vps/fs.sh"
ln -s "$REPO_ROOT/lib/vps/fs.sh" "$snap_symlink_lib/lib/vps/fs.sh"
fails "validate_snapshot_sources rejects a symlinked lib module" \
  validate_snapshot_sources "$snap_symlink_lib"

snap_missing_py="$WORK/snapshot-missing-py"
make_snapshot_fixture "$snap_missing_py"
rm -f "$snap_missing_py"/locks/python/*.txt
fails "validate_snapshot_sources rejects missing Python locks" \
  validate_snapshot_sources "$snap_missing_py"

snap_dest="$WORK/snapshot-dry-dest"
DRY_RUN=1
succeeds "stage_verify_snapshot dry-run is a no-op" \
  stage_verify_snapshot "$REPO_ROOT" "$snap_dest"
if [[ ! -e $snap_dest ]]; then
  pass "stage_verify_snapshot dry-run creates no destination"
else
  fail "stage_verify_snapshot dry-run creates no destination"
fi
DRY_RUN=0

# ---------------------------------------------------------------------------
section "system update stage"

list_out="$("$REPO_ROOT/scripts/install-vps.sh" --list)"
if [[ $list_out == *"scripts/vps/00-update.sh"* ]]; then
  pass "install-vps.sh --list includes the update stage"
else
  fail "install-vps.sh --list includes the update stage"
fi

mkdir -p "$WORK/home"
update_out="$(HOME="$WORK/home" LANG=C.UTF-8 "$REPO_ROOT/scripts/install-vps.sh" \
  --dry-run --yes --only update 2>&1)"
if [[ $update_out == *"[dry-run] apt-get update"* \
  && $update_out == *"[dry-run] apt-get -y upgrade"* ]]; then
  pass "install-vps.sh --dry-run --only update plans apt update + upgrade"
else
  fail "install-vps.sh --dry-run --only update plans apt update + upgrade"
fi

# ---------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
(( TESTS_FAILED == 0 ))
