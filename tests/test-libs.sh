#!/usr/bin/env bash
# =============================================================================
#  test-libs.sh — non-destructive tests for Fedora shared helpers
#
#  Run as your normal user (no sudo, no network, no system changes):
#      bash tests/test-libs.sh
#
#  All temporary state lives under one mktemp directory removed on exit.
# =============================================================================
set -euo pipefail

TEST_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/offensive-box-setup-tests.XXXXXX")

cleanup() {
    rm -rf -- "$WORK"
    return 0
}
trap cleanup EXIT

# shellcheck source=../lib/fedora/common.sh
source "$REPO_ROOT/lib/fedora/common.sh"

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

# Keep every helper isolated to a throwaway target home/state tree.
DRY_RUN=0
CURRENT_LOG=""
LOG_DIR="$WORK/logs"
USER_RUN_DBUS=0
TARGET_USER=$(id -un)
TARGET_GROUP=$(id -gn)
TARGET_UID=$(id -u)
TARGET_HOME="$WORK/home"
mkdir -p "$TARGET_HOME/.local/bin"

# ---------------------------------------------------------------------------
section "manifest parsing"
fixture_plain="$WORK/manifest.ini"
cat > "$fixture_plain" <<'EOF'
# prose
[media]
one
# skip me
[other]
two
EOF
mapfile -t parsed_plain < <(read_pkg_section "$fixture_plain" media)
check_eq "plain manifest parses matching section" "${parsed_plain[*]}" "one"
mapfile -t parsed_missing < <(read_pkg_section "$fixture_plain" missing)
check_eq "plain manifest missing section is empty" "${#parsed_missing[@]}" "0"

if read_pkg_section "$USER_APPS_DOC" media | grep -qx ffmpeg; then
    pass "fedora-user-apps [media] includes ffmpeg"
else
    fail "fedora-user-apps [media] includes ffmpeg"
fi
if read_pkg_section "$SECURITY_TOOLS_DOC" web | grep -qx nuclei; then
    pass "fedora-pentest [web] includes nuclei"
else
    fail "fedora-pentest [web] includes nuclei"
fi

# ---------------------------------------------------------------------------
section "pin/stamp helpers"
bin_dir="$WORK/bin"
mkdir -p "$bin_dir"
tool_bin="$bin_dir/demo-tool"
printf '#!/bin/sh\nexit 0\n' > "$tool_bin"
chmod 0755 "$tool_bin"
tool_sha=$(sha256_file "$tool_bin")

stamp="$WORK/stamps/demo.stamp"
DRY_RUN=1
write_stamp "$stamp" "v1" "$tool_bin"
if [[ ! -e $stamp ]]; then
    pass "write_stamp is a no-op under --dry-run"
else
    fail "write_stamp is a no-op under --dry-run"
fi
DRY_RUN=0

write_stamp "$stamp" "v1" "$tool_bin"
if [[ -f $stamp && ! -L $stamp ]]; then
    pass "write_stamp creates a regular stamp file"
else
    fail "write_stamp creates a regular stamp file"
fi
check_eq "write_stamp records key and executable hash" \
    "$(cat "$stamp")" "v1"$'\n'"sha256=${tool_sha}"
succeeds "stamp_matches accepts matching key and hash" \
    stamp_matches "$stamp" "v1" "$tool_bin"
fails "stamp_matches rejects wrong key" \
    stamp_matches "$stamp" "v2" "$tool_bin"

bad_hash_stamp="$WORK/stamps/bad-hash.stamp"
printf 'v1\nsha256=%064d\n' 0 > "$bad_hash_stamp"
fails "stamp_matches rejects wrong executable hash" \
    stamp_matches "$bad_hash_stamp" "v1" "$tool_bin"

symlink_stamp="$WORK/stamps/link.stamp"
ln -s "$stamp" "$symlink_stamp"
fails "stamp_matches rejects symlinked stamps" \
    stamp_matches "$symlink_stamp" "v1" "$tool_bin"

non_exec_bin="$bin_dir/non-exec"
printf '#!/bin/sh\n' > "$non_exec_bin"
chmod 0644 "$non_exec_bin"
fails "stamp_matches rejects non-executable files" \
    stamp_matches "$stamp" "v1" "$non_exec_bin"
fails "write_stamp rejects a missing executable" \
    write_stamp "$WORK/stamps/missing.stamp" "v1" "$WORK/missing"

# ---------------------------------------------------------------------------
section "archive verification and safety"
payload="$WORK/payload.bin"
printf 'verified payload\n' > "$payload"
payload_sha=$(sha256_file "$payload")
upper_sha=${payload_sha^^}

succeeds "sha256_matches accepts a matching lowercase hash" \
    sha256_matches "$payload" "$payload_sha"
succeeds "sha256_matches accepts a matching uppercase hash" \
    sha256_matches "$payload" "$upper_sha"
fails "sha256_matches rejects a mismatched hash" \
    sha256_matches "$payload" "$(printf '%064d' 0)"
fails "sha256_matches rejects a malformed pin" \
    sha256_matches "$payload" "not-a-sha256"
payload_link="$WORK/payload.link"
ln -s "$payload" "$payload_link"
fails "sha256_matches rejects symlinked files" \
    sha256_matches "$payload_link" "$payload_sha"

verify_copy="$WORK/verify-copy.bin"
cp "$payload" "$verify_copy"
succeeds "verify_archive accepts a verified file" \
    verify_archive "$verify_copy" "$payload_sha" "test payload"
fails "verify_archive rejects an empty pin" \
    verify_archive "$verify_copy" "" "test payload"
fails "verify_archive rejects a malformed pin" \
    verify_archive "$verify_copy" "abc" "test payload"

mismatch_copy="$WORK/mismatch-copy.bin"
cp "$payload" "$mismatch_copy"
fails "verify_archive rejects a mismatched file" \
    verify_archive "$mismatch_copy" "$(printf '%064d' 0)" "test payload"
if [[ ! -e $mismatch_copy ]]; then
    pass "verify_archive removes a mismatched download"
else
    fail "verify_archive removes a mismatched download"
fi

download_dest="$WORK/downloaded.bin"
DRY_RUN=1
succeeds "download_verified dry-run accepts an HTTPS URL" \
    download_verified "https://example.invalid/archive.tar.gz" "$payload_sha" "$download_dest" "demo"
if [[ ! -e $download_dest ]]; then
    pass "download_verified dry-run writes nothing"
else
    fail "download_verified dry-run writes nothing"
fi
fails "download_verified refuses non-HTTPS URLs" \
    download_verified "http://example.invalid/archive.tar.gz" "$payload_sha" "$download_dest" "demo"
DRY_RUN=0

cached="$WORK/cached.bin"
cp "$payload" "$cached"
succeeds "ensure_downloaded_verified reuses a matching local file" \
    ensure_downloaded_verified "https://example.invalid/archive.tar.gz" "$payload_sha" "$cached" "demo"
fails "ensure_downloaded_verified rejects an invalid pin" \
    ensure_downloaded_verified "https://example.invalid/archive.tar.gz" "bad" "$cached" "demo"

python3 - "$WORK" <<'PY'
import io
import sys
import tarfile
import zipfile

work = sys.argv[1]


def add_tar_member(tf, name, data=None, symlink=None, fifo=False):
    info = tarfile.TarInfo(name)
    if symlink is not None:
        info.type = tarfile.SYMTYPE
        info.linkname = symlink
        tf.addfile(info)
    elif fifo:
        info.type = tarfile.FIFOTYPE
        tf.addfile(info)
    else:
        content = data if data is not None else b"hello\n"
        info.size = len(content)
        tf.addfile(info, io.BytesIO(content))


with tarfile.open(f"{work}/safe.tar", "w") as tf:
    add_tar_member(tf, "pkg/file.txt")

with tarfile.open(f"{work}/traversal.tar", "w") as tf:
    add_tar_member(tf, "../escape.txt")

with tarfile.open(f"{work}/absolute.tar", "w") as tf:
    add_tar_member(tf, "/etc/escape.txt")

with tarfile.open(f"{work}/symlink-escape.tar", "w") as tf:
    add_tar_member(tf, "pkg/link", symlink="../../outside")

with tarfile.open(f"{work}/fifo.tar", "w") as tf:
    add_tar_member(tf, "pkg/pipe", fifo=True)

with zipfile.ZipFile(f"{work}/safe.zip", "w") as zf:
    zf.writestr("pkg/file.txt", "hello\n")

with zipfile.ZipFile(f"{work}/traversal.zip", "w") as zf:
    zf.writestr("../escape.txt", "bad\n")

with zipfile.ZipFile(f"{work}/symlink-escape.zip", "w") as zf:
    info = zipfile.ZipInfo("pkg/link")
    info.external_attr = 0o120777 << 16
    zf.writestr(info, "../../outside")
PY

succeeds "assert_safe_archive accepts a safe tar" \
    assert_safe_archive "$WORK/safe.tar" tar
succeeds "assert_safe_archive accepts a safe zip" \
    assert_safe_archive "$WORK/safe.zip" zip
fails "assert_safe_archive rejects tar path traversal" \
    assert_safe_archive "$WORK/traversal.tar" tar
fails "assert_safe_archive rejects tar absolute paths" \
    assert_safe_archive "$WORK/absolute.tar" tar
fails "assert_safe_archive rejects tar escaping symlinks" \
    assert_safe_archive "$WORK/symlink-escape.tar" tar
fails "assert_safe_archive rejects tar FIFO entries" \
    assert_safe_archive "$WORK/fifo.tar" tar
fails "assert_safe_archive rejects zip path traversal" \
    assert_safe_archive "$WORK/traversal.zip" zip
fails "assert_safe_archive rejects zip escaping symlinks" \
    assert_safe_archive "$WORK/symlink-escape.zip" zip

# ---------------------------------------------------------------------------
section "user-file staging, backups, and symlink safety"
src="$WORK/dot-src.txt"
dest="$TARGET_HOME/.config/demo/file.conf"
printf 'first\n' > "$src"
printf 'original\n' > "$WORK/original.txt"

DRY_RUN=1
install_user_file "$WORK/original.txt" "$dest" 0644 0 "demo" >/dev/null
if [[ ! -e $dest && ! -e $dest.orig-f45 ]]; then
    pass "install_user_file dry-run creates nothing"
else
    fail "install_user_file dry-run creates nothing"
fi
DRY_RUN=0

install_user_file "$src" "$dest" 0644 0 "demo" >/dev/null
check_eq "install_user_file writes the source content" "$(cat "$dest")" "first"
check_eq "install_user_file applies the requested mode" "$(stat -c %a "$dest")" "644"
install_user_file "$src" "$dest" 0644 0 "demo" >/dev/null
check_eq "install_user_file is idempotent" "$(cat "$dest")" "first"

printf 'second\n' > "$src"
install_user_file "$src" "$dest" 0644 0 "demo" >/dev/null
check_eq "install_user_file backs up and overwrites existing destinations" \
    "$(cat "$dest")" "second"
check_eq "install_user_file preserves the original backup" \
    "$(cat "$dest.orig-f45")" "first"
printf 'third\n' > "$src"
install_user_file "$src" "$dest" 0644 0 "demo" >/dev/null
check_eq "install_user_file keeps modified files when a backup exists" \
    "$(cat "$dest")" "second"
check_eq "install_user_file preserves the original backup after a skip" \
    "$(cat "$dest.orig-f45")" "first"
install_user_file "$src" "$dest" 0644 1 "demo" >/dev/null
check_eq "install_user_file force overwrites a modified file" \
    "$(cat "$dest")" "third"

existing_dest="$TARGET_HOME/.config/demo/existing.conf"
printf 'before\n' > "$existing_dest"
printf 'after\n' > "$src"
install_user_file "$src" "$existing_dest" 0644 0 "existing" >/dev/null
check_eq "install_user_file overwrites unbacked existing file" \
    "$(cat "$existing_dest")" "after"
check_eq "install_user_file creates .orig-f45 backup for existing file" \
    "$(cat "$existing_dest.orig-f45")" "before"

symlink_dest="$TARGET_HOME/.config/demo/link.conf"
printf 'target\n' > "$WORK/symlink-target.txt"
ln -s "$WORK/symlink-target.txt" "$symlink_dest"
fails "install_user_file refuses symlink destinations" \
    install_user_file "$src" "$symlink_dest" 0644 1 "symlink"
check_eq "install_user_file leaves symlink targets untouched" \
    "$(cat "$WORK/symlink-target.txt")" "target"

outside_dir="$WORK/outside"
mkdir -p "$outside_dir"
ln -s "$outside_dir" "$TARGET_HOME/symlink-dir"
fails "install_user_file refuses symlinked parent directories" \
    install_user_file "$src" "$TARGET_HOME/symlink-dir/escape.conf" 0644 1 "escape"
if [[ ! -e $outside_dir/escape.conf ]]; then
    pass "install_user_file does not write through symlinked parents"
else
    fail "install_user_file does not write through symlinked parents"
fi

ln -s "$src" "$WORK/src-link.txt"
fails "install_user_file refuses symlink sources" \
    install_user_file "$WORK/src-link.txt" "$TARGET_HOME/.config/demo/src-link.conf" 0644 1 "src"

stdin_dest="$TARGET_HOME/.config/demo/stdin.conf"
install_user_from_stdin "$stdin_dest" 0600 <<< "stdin content"
check_eq "install_user_from_stdin writes stdin content" \
    "$(cat "$stdin_dest")" "stdin content"
check_eq "install_user_from_stdin applies the requested mode" \
    "$(stat -c %a "$stdin_dest")" "600"

stdin_link="$TARGET_HOME/.config/demo/stdin-link.conf"
ln -s "$WORK/symlink-target.txt" "$stdin_link"
fails "install_user_from_stdin refuses symlink destinations" \
    install_user_from_stdin "$stdin_link" 0644 <<< "bad"

succeeds "ensure_owned_dir creates nested directories for the target user" \
    ensure_owned_dir "$TARGET_HOME/.local/share/demo/nested"
if [[ -d $TARGET_HOME/.local/share/demo/nested ]]; then
    pass "ensure_owned_dir nested directory exists"
else
    fail "ensure_owned_dir nested directory exists"
fi
fails "ensure_owned_dir refuses symlinked directory components" \
    ensure_owned_dir "$TARGET_HOME/symlink-dir/nested"
fails "assert_not_symlink_path rejects symlinked components" \
    assert_not_symlink_path "$TARGET_HOME/symlink-dir/file"

# ---------------------------------------------------------------------------
section "target-user helpers"
succeeds "user_in_group detects the primary group" \
    user_in_group "$TARGET_USER" "$TARGET_GROUP"
fails "user_in_group rejects an unknown group" \
    user_in_group "$TARGET_USER" "__fedora_setup_missing_group__"
succeeds "ensure_user_in_group accepts an existing membership" \
    ensure_user_in_group "$TARGET_GROUP"
rc=0
ensure_user_in_group "__fedora_setup_missing_group__" >/dev/null 2>&1 || rc=$?
check_eq "ensure_user_in_group returns 1 for a missing group" "$rc" "1"
DRY_RUN=1
succeeds "ensure_user_in_group dry-run reports membership changes as no-op" \
    ensure_user_in_group "__fedora_setup_missing_group__"
DRY_RUN=0

marker="$WORK/run-marker"
DRY_RUN=1
run touch "$marker" >/dev/null
run_try touch "$marker" >/dev/null
if [[ ! -e $marker ]]; then
    pass "run/run_try dry-run do not execute commands"
else
    fail "run/run_try dry-run do not execute commands"
fi
DRY_RUN=0
run touch "$marker" >/dev/null
if [[ -e $marker ]]; then
    pass "run executes commands outside dry-run"
else
    fail "run executes commands outside dry-run"
fi
rc=0
run_try sh -c 'exit 7' >/dev/null 2>&1 || rc=$?
check_eq "run_try returns the command's actual status" "$rc" "7"

user_marker="$WORK/user-marker"
DRY_RUN=1
run_as_user touch "$user_marker" >/dev/null
if [[ ! -e $user_marker ]]; then
    pass "run_as_user dry-run creates nothing"
else
    fail "run_as_user dry-run creates nothing"
fi
DRY_RUN=0
run_as_user touch "$user_marker" >/dev/null
if [[ -e $user_marker ]]; then
    pass "run_as_user executes as the target context"
else
    fail "run_as_user executes as the target context"
fi
rc=0
run_as_user_try sh -c 'exit 3' >/dev/null 2>&1 || rc=$?
check_eq "run_as_user_try returns the command's actual status" "$rc" "3"
export FW_TEST_SECRET=leak
succeeds "run_as_user sanitizes the environment" \
    run_as_user sh -c 'test -z "$FW_TEST_SECRET"'
unset FW_TEST_SECRET
check_eq "run_as_user_capture returns command output" \
    "$(run_as_user_capture sh -c 'printf captured')" "captured"
DRY_RUN=1
check_eq "run_as_user_capture still reads values during dry-run" \
    "$(run_as_user_capture sh -c 'printf dry-capture')" "dry-capture"
DRY_RUN=0

fails "require_cmds rejects missing commands" \
    require_cmds __fedora_setup_missing_command__
succeeds "require_cmds accepts installed commands" require_cmds sh

# ---------------------------------------------------------------------------
section "GNOME gsettings merge helpers"
check_eq "merge_gsettings_list_value preserves and merges entries" \
    "$(merge_gsettings_list_value "['user@ext', 'remove@ext']" "['add@ext']" "['remove@ext']")" \
    "['user@ext', 'add@ext']"
check_eq "merge_gsettings_list_value deduplicates entries" \
    "$(merge_gsettings_list_value "['a@ext']" "['a@ext']" "[]")" "['a@ext']"
check_eq "merge_gsettings_list_value handles malformed current values" \
    "$(merge_gsettings_list_value "not-a-list" "['a@ext']" "[]")" "['a@ext']"

gnome_home="$WORK/gnome-home"
mkdir -p "$gnome_home/.local/bin"
fake_gsettings="$gnome_home/.local/bin/gsettings"
set_log="$WORK/gsettings-set.log"
get_log="$WORK/gsettings-get.log"
cat > "$fake_gsettings" <<EOF
#!/bin/sh
set -eu
case "\${1:-}" in
    get)
        printf '%s %s %s\n' "\$2" "\$3" >> '$get_log'
        case "\${3:-}" in
            enabled-extensions) cat '$WORK/get-enabled' ;;
            disabled-extensions) cat '$WORK/get-disabled' ;;
            *) exit 1 ;;
        esac
        ;;
    set)
        printf '%s %s %s\n' "\$2" "\$3" "\$4" >> '$set_log'
        ;;
    *) exit 1 ;;
esac
EOF
chmod 0755 "$fake_gsettings"
printf "['user@ext', 'remove@ext']\n" > "$WORK/get-enabled"
printf "['old@ext', 'add@ext']\n" > "$WORK/get-disabled"

(
    TARGET_USER=$(id -un)
    TARGET_GROUP=$(id -gn)
    # shellcheck disable=SC2034  # read by sourced user helpers
    TARGET_UID=$(id -u)
    TARGET_HOME=$gnome_home
    DRY_RUN=0
    # shellcheck disable=SC2034  # read by sourced user helpers
    USER_RUN_DBUS=0
    gnome_merge_extension_lists "['add@ext']" "['remove@ext']"
) >/dev/null
check_eq "gnome_merge_extension_lists merges enabled and disabled lists" \
    "$(cat "$set_log")" \
    "org.gnome.shell enabled-extensions ['user@ext', 'add@ext']"$'\n'"org.gnome.shell disabled-extensions ['old@ext', 'remove@ext']"
check_eq "gnome_merge_extension_lists reads both lists once" \
    "$(wc -l < "$get_log" | tr -d ' ')" "2"

printf "['user@ext']\n" > "$WORK/get-enabled"
printf "['new@ext', 'off@ext']\n" > "$WORK/get-disabled"
: > "$set_log"
: > "$get_log"
(
    TARGET_USER=$(id -un)
    TARGET_GROUP=$(id -gn)
    # shellcheck disable=SC2034  # read by sourced user helpers
    TARGET_UID=$(id -u)
    TARGET_HOME=$gnome_home
    DRY_RUN=0
    # shellcheck disable=SC2034  # read by sourced user helpers
    USER_RUN_DBUS=0
    gnome_enable_extension "new@ext"
) >/dev/null
check_eq "gnome_enable_extension enables and undeclares disabled entry" \
    "$(cat "$set_log")" \
    "org.gnome.shell enabled-extensions ['user@ext', 'new@ext']"$'\n'"org.gnome.shell disabled-extensions ['off@ext']"

: > "$set_log"
: > "$get_log"
(
    TARGET_USER=$(id -un)
    TARGET_GROUP=$(id -gn)
    # shellcheck disable=SC2034  # read by sourced user helpers
    TARGET_UID=$(id -u)
    TARGET_HOME=$gnome_home
    DRY_RUN=1
    # shellcheck disable=SC2034  # read by sourced user helpers
    USER_RUN_DBUS=0
    gnome_merge_extension_lists "['add@ext']" "['remove@ext']"
    gnome_apply_settings org.gnome.desktop.interface color-scheme prefer-dark
) >/dev/null
if [[ ! -s $set_log && ! -s $get_log ]]; then
    pass "GNOME merge/apply dry-run does not invoke gsettings"
else
    fail "GNOME merge/apply dry-run does not invoke gsettings"
fi

# ---------------------------------------------------------------------------
section "system update stage"

update_help=$(bash "$REPO_ROOT/scripts/fedora/00-system-update.sh" --help)
if [[ $update_help == *"dnf upgrade"* ]]; then
    pass "00-system-update.sh help documents the dry-run upgrade command"
else
    fail "00-system-update.sh help documents the dry-run upgrade command"
fi
if bash "$REPO_ROOT/scripts/fedora/00-system-update.sh" --bogus >/dev/null 2>&1; then
    fail "00-system-update.sh rejects unknown options"
else
    pass "00-system-update.sh rejects unknown options"
fi

# ---------------------------------------------------------------------------
section "lifecycle and logging"
lifecycle_logs="$WORK/lifecycle-logs"
succeeds "stage_init/stage_done write a 0640 log under --dry-run" \
    bash -c '
        set -euo pipefail
        source "$1/lib/fedora/common.sh"
        require_root() { :; }
        require_fedora45() { :; }
        DRY_RUN=1
        FEDORA_SETUP_LOG_DIR=$2
        stage_init "Lifecycle test"
        info "lifecycle marker"
        stage_done "Lifecycle done"
        [[ -n $CURRENT_LOG && -f $CURRENT_LOG ]]
        [[ $(stat -c %a "$CURRENT_LOG") == 640 ]]
        grep -q "Lifecycle test" "$CURRENT_LOG"
        grep -q "lifecycle marker" "$CURRENT_LOG"
        grep -Fq "Log: $CURRENT_LOG" "$CURRENT_LOG"
    ' _ "$REPO_ROOT" "$lifecycle_logs"

if find "$lifecycle_logs" -type f -name '*.log' | grep -q .; then
    pass "lifecycle log file exists on disk"
else
    fail "lifecycle log file exists on disk"
fi

ln -s "$WORK" "$WORK/log-link"
fails "init_logging refuses a symlinked log directory" \
    bash -c '
        set -euo pipefail
        source "$1/lib/fedora/common.sh"
        DRY_RUN=1
        FEDORA_SETUP_LOG_DIR=$2
        init_logging
    ' _ "$REPO_ROOT" "$WORK/log-link"

# ---------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
(( TESTS_FAILED == 0 ))
