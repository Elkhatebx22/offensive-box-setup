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
check_eq "merge_gsettings_list_value handles typed GVariant lists" \
    "$(merge_gsettings_list_value "@as []" "['/repo/path/']" "[]")" "['/repo/path/']"

gnome_home="$WORK/gnome-home"
mkdir -p "$gnome_home/.local/bin"
fake_gsettings="$gnome_home/.local/bin/gsettings"
set_log="$WORK/gsettings-set.log"
get_log="$WORK/gsettings-get.log"
cat > "$fake_gsettings" <<EOF
#!/bin/sh
set -eu
schemadir=""
if [ "\${1:-}" = --schemadir ]; then
    schemadir=\$2
    shift 2
fi
case "\${1:-}" in
    get)
        printf '%s %s %s\n' "\$2" "\$3" >> '$get_log'
        case "\${3:-}" in
            enabled-extensions) cat '$WORK/get-enabled' ;;
            disabled-extensions) cat '$WORK/get-disabled' ;;
            custom-keybindings) cat '$WORK/get-custom-keybindings' ;;
            *) exit 1 ;;
        esac
        ;;
    set)
        if [ -n "\$schemadir" ]; then
            printf '%s %s %s %s %s\n' --schemadir "\$schemadir" "\$2" "\$3" "\$4" >> '$set_log'
        else
            printf '%s %s %s\n' "\$2" "\$3" "\$4" >> '$set_log'
        fi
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

check_eq "gvariant_string quotes strings for gsettings" \
    "$(gvariant_string "hello world")" "'hello world'"
check_eq "gnome_binding_normalize canonicalizes modifier order and aliases" \
    "$(gnome_binding_normalize "<Shift><Super>b")" "shift+super+b"
check_eq "gnome_binding_normalize lowercases key names" \
    "$(gnome_binding_normalize "<Super>Return")" "super+return"
reserved_ok=1
for chord in "<Super>v" "<Super>m" "<Super>q" "<Super>1" "<Super><Ctrl>1" \
    "<Super><Shift>0" "<Super>Left" "<Super>Escape" "<Alt>F2" "Print" "<Ctrl><Alt>g"; do
    gnome_binding_is_reserved "$chord" || reserved_ok=0
done
check_eq "gnome_binding_is_reserved flags known taken chords" "$reserved_ok" "1"
free_ok=1
for chord in "<Super>Return" "<Super>e" "<Super><Shift>b" "<Super><Shift>c" \
    "<Super><Shift>o" "<Super>b" "<Super>f" "<Super><Alt>t"; do
    ! gnome_binding_is_reserved "$chord" || free_ok=0
done
check_eq "repo-managed shortcut chords are not reserved" "$free_ok" "1"

printf "['/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom0/']\n" \
    > "$WORK/get-custom-keybindings"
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
    gnome_apply_custom_keybindings \
        terminal "Terminal" "/usr/bin/kitty" "<Super>Return" \
        files "Files" "/usr/bin/nautilus" "<Super>e"
) >/dev/null
custom_base="org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings"
check_eq "gnome_apply_custom_keybindings writes fields and preserves existing entries" \
    "$(cat "$set_log")" \
    "${custom_base}/offensive_box_setup_terminal/ name 'Terminal'"$'\n'"${custom_base}/offensive_box_setup_terminal/ command '/usr/bin/kitty'"$'\n'"${custom_base}/offensive_box_setup_terminal/ binding '<Super>Return'"$'\n'"${custom_base}/offensive_box_setup_files/ name 'Files'"$'\n'"${custom_base}/offensive_box_setup_files/ command '/usr/bin/nautilus'"$'\n'"${custom_base}/offensive_box_setup_files/ binding '<Super>e'"$'\n'"org.gnome.settings-daemon.plugins.media-keys custom-keybindings ['/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom0/', '/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/offensive_box_setup_terminal/', '/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/offensive_box_setup_files/']"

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
    gnome_apply_custom_keybindings \
        terminal "Terminal" "/usr/bin/kitty" "<Super>Return"
) >/dev/null
if [[ ! -s $set_log && ! -s $get_log ]]; then
    pass "GNOME merge/apply dry-run does not invoke gsettings"
else
    fail "GNOME merge/apply dry-run does not invoke gsettings"
fi

schemadir="$gnome_home/.local/share/gnome-shell/extensions/demo@example.org/schemas"
mkdir -p "$schemadir"
: > "$schemadir/gschemas.compiled"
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
    gnome_apply_settings_schemadir "$schemadir" \
        org.gnome.shell.extensions.demo enabled true \
        org.gnome.shell.extensions.demo width 250
) >/dev/null
check_eq "gnome_apply_settings_schemadir applies schema-dir keys in order" \
    "$(cat "$set_log")" \
    "--schemadir $schemadir org.gnome.shell.extensions.demo enabled true"$'\n'"--schemadir $schemadir org.gnome.shell.extensions.demo width 250"

: > "$set_log"
missing_schemadir="$gnome_home/.local/share/gnome-shell/extensions/missing@example.org/schemas"
dry_schemadir_out=$(
    DRY_RUN=1
    gnome_apply_settings_schemadir "$missing_schemadir" \
        org.gnome.shell.extensions.demo width 250
)
if [[ $dry_schemadir_out == *"[dry-run]"* \
    && $dry_schemadir_out == *"width = 250"* \
    && ! -s $set_log ]]; then
    pass "gnome_apply_settings_schemadir dry-run plans without compiled schemas"
else
    fail "gnome_apply_settings_schemadir dry-run plans without compiled schemas (got: $dry_schemadir_out)"
fi

missing_schemadir_rc=0
(
    TARGET_USER=$(id -un)
    TARGET_GROUP=$(id -gn)
    # shellcheck disable=SC2034  # read by sourced user helpers
    TARGET_UID=$(id -u)
    TARGET_HOME=$gnome_home
    DRY_RUN=0
    # shellcheck disable=SC2034  # read by sourced user helpers
    USER_RUN_DBUS=0
    gnome_apply_settings_schemadir "$missing_schemadir" \
        org.gnome.shell.extensions.demo width 250
) >/dev/null 2>&1 || missing_schemadir_rc=$?
check_eq "gnome_apply_settings_schemadir requires compiled schemas" \
    "$missing_schemadir_rc" "1"

fails "gnome_apply_settings_schemadir rejects relative schema directories" \
    gnome_apply_settings_schemadir "relative/schemas" \
        org.gnome.shell.extensions.demo width 250
fails "gnome_apply_settings_schemadir rejects incomplete key/value triples" \
    gnome_apply_settings_schemadir "$schemadir" \
        org.gnome.shell.extensions.demo width

rr_conf="$gnome_home/.config/run-or-raise/shortcuts.conf"
mkdir -p "$(dirname "$rr_conf")"
printf '%s\n' '# user shortcut' '<Super><Shift>r,firefox,,' > "$rr_conf"
(
    TARGET_USER=$(id -un)
    TARGET_GROUP=$(id -gn)
    # shellcheck disable=SC2034  # read by sourced user helpers
    TARGET_UID=$(id -u)
    TARGET_HOME=$gnome_home
    DRY_RUN=0
    # shellcheck disable=SC2034  # read by sourced user helpers
    USER_RUN_DBUS=0
    gnome_apply_run_or_raise_shortcuts "$rr_conf" \
        "<Super>b,/usr/bin/burpsuite,burp," \
        "<Super><Shift>t,/usr/bin/t3code,t3code,"
) >/dev/null
expected_rr=$(cat <<'EOF'
# user shortcut
<Super><Shift>r,firefox,,

# >>> offensive-box-setup run-or-raise >>>
<Super>b,/usr/bin/burpsuite,burp,
<Super><Shift>t,/usr/bin/t3code,t3code,
# <<< offensive-box-setup run-or-raise <<<
EOF
)
check_eq "gnome_apply_run_or_raise_shortcuts adds managed block and preserves user entries" \
    "$(cat "$rr_conf")" "$expected_rr"
printf '%s\n' '<Super><Shift>u,kitty,,' >> "$rr_conf"
(
    TARGET_USER=$(id -un)
    TARGET_GROUP=$(id -gn)
    # shellcheck disable=SC2034  # read by sourced user helpers
    TARGET_UID=$(id -u)
    TARGET_HOME=$gnome_home
    DRY_RUN=0
    # shellcheck disable=SC2034  # read by sourced user helpers
    USER_RUN_DBUS=0
    gnome_apply_run_or_raise_shortcuts "$rr_conf" \
        "<Super>b,/usr/bin/burpsuite2,burp,"
) >/dev/null
expected_rr=$(cat <<'EOF'
# user shortcut
<Super><Shift>r,firefox,,

# >>> offensive-box-setup run-or-raise >>>
<Super>b,/usr/bin/burpsuite2,burp,
# <<< offensive-box-setup run-or-raise <<<
<Super><Shift>u,kitty,,
EOF
)
check_eq "gnome_apply_run_or_raise_shortcuts replaces its block in place" \
    "$(cat "$rr_conf")" "$expected_rr"

rr_dry_conf="$gnome_home/.config/run-or-raise/dry.conf"
(
    TARGET_USER=$(id -un)
    TARGET_GROUP=$(id -gn)
    # shellcheck disable=SC2034  # read by sourced user helpers
    TARGET_UID=$(id -u)
    TARGET_HOME=$gnome_home
    DRY_RUN=1
    # shellcheck disable=SC2034  # read by sourced user helpers
    USER_RUN_DBUS=0
    gnome_apply_run_or_raise_shortcuts "$rr_dry_conf" "<Super>z,true,,"
) >/dev/null
if [[ ! -e $rr_dry_conf ]]; then
    pass "gnome_apply_run_or_raise_shortcuts dry-run does not write files"
else
    fail "gnome_apply_run_or_raise_shortcuts dry-run does not write files"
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
section "dry-run package availability queries"

dnf_stub_dir="$WORK/dnf-stub"
mkdir -p "$dnf_stub_dir"
cat > "$dnf_stub_dir/dnf" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${DNF_STUB_LOG:?}"
if [[ ${DNF_STUB_MODE:-available} == unavailable ]]; then
    exit 1
fi
printf '%s\n' "${@: -1}"
EOF
chmod 0755 "$dnf_stub_dir/dnf"

dnf_dry_log="$WORK/dnf-dry.log"
dnf_dry_out=$(
    set -e
    source "$REPO_ROOT/lib/fedora/common.sh"
    DRY_RUN=1
    PATH="$dnf_stub_dir:$PATH"
    DNF_STUB_LOG="$dnf_dry_log"
    export PATH DNF_STUB_LOG
    pkg_available java-25-openjdk-devel
)
if [[ $dnf_dry_out == *"[dry-run]"* && $dnf_dry_out == *"dnf repoquery"* \
    && $dnf_dry_out == *"java-25-openjdk-devel"* ]]; then
    pass "pkg_available dry-run prints its simulated availability decision"
else
    fail "pkg_available dry-run prints its simulated availability decision (got: $dnf_dry_out)"
fi
if [[ ! -e $dnf_dry_log ]]; then
    pass "pkg_available dry-run does not invoke dnf repoquery"
else
    fail "pkg_available dry-run does not invoke dnf repoquery (calls: $(cat "$dnf_dry_log"))"
fi

dnf_normal_log="$WORK/dnf-normal.log"
if (
    source "$REPO_ROOT/lib/fedora/common.sh"
    DRY_RUN=0
    PATH="$dnf_stub_dir:$PATH"
    DNF_STUB_LOG="$dnf_normal_log"
    export PATH DNF_STUB_LOG
    pkg_available java-25-openjdk-devel
) >/dev/null 2>&1; then
    pass "pkg_available outside dry-run accepts an available package"
else
    fail "pkg_available outside dry-run accepts an available package"
fi
if [[ -f $dnf_normal_log ]] \
    && grep -Fq 'repoquery' "$dnf_normal_log" \
    && grep -Fq 'java-25-openjdk-devel' "$dnf_normal_log"; then
    pass "pkg_available outside dry-run still queries dnf repoquery"
else
    fail "pkg_available outside dry-run still queries dnf repoquery"
fi

set +e
(
    source "$REPO_ROOT/lib/fedora/common.sh"
    DRY_RUN=0
    PATH="$dnf_stub_dir:$PATH"
    DNF_STUB_LOG="$WORK/dnf-unavailable.log"
    DNF_STUB_MODE=unavailable
    export PATH DNF_STUB_LOG DNF_STUB_MODE
    pkg_available java-25-openjdk-devel
) >/dev/null 2>&1
dnf_unavailable_rc=$?
set -e
check_eq "pkg_available outside dry-run rejects an unavailable package" \
    "$dnf_unavailable_rc" "1"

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
section "memory stage fstab swap priority"

# shellcheck source=../scripts/fedora/12-memory.sh
source "$REPO_ROOT/scripts/fedora/12-memory.sh"

mem_swapfile="/var/swap/swapfile"
mem_entry="${mem_swapfile} none swap defaults,pri=10 0 0"

mem_fstab_ok="$WORK/mem-fstab-ok"
mem_fstab_ok_expected="$WORK/mem-fstab-ok.expected"
cat > "$mem_fstab_ok" <<EOF
UUID=test / btrfs defaults 0 0
${mem_swapfile} none swap defaults,pri=10 0 0
EOF
cp "$mem_fstab_ok" "$mem_fstab_ok_expected"
if (
    DRY_RUN=0
    SWAPFILE=$mem_swapfile
    SWAP_PRIORITY=10
    FSTAB_ENTRY=$mem_entry
    FSTAB_FILE=$mem_fstab_ok
    systemctl() { return 0; }
    ensure_fstab_entry
) >/dev/null 2>&1; then
    pass "fstab entry already carrying pri=10 is accepted"
else
    fail "fstab entry already carrying pri=10 is accepted"
fi
check_eq "fstab entry already carrying pri=10 is left byte-identical" \
    "$(cat "$mem_fstab_ok")" "$(cat "$mem_fstab_ok_expected")"
if [[ ! -e "$mem_fstab_ok.bak-12-memory" ]]; then
    pass "unchanged fstab entry does not create a backup"
else
    fail "unchanged fstab entry does not create a backup"
fi

mem_fstab_repair="$WORK/mem-fstab-repair"
mem_fstab_repair_orig="$WORK/mem-fstab-repair.orig"
cat > "$mem_fstab_repair" <<EOF
UUID=test / btrfs defaults 0 0
${mem_swapfile} none swap defaults 0 0
EOF
cp "$mem_fstab_repair" "$mem_fstab_repair_orig"
mem_fstab_reload_log="$WORK/mem-fstab-reload.log"
set +e
mem_repair_out=$(
    DRY_RUN=0
    SWAPFILE=$mem_swapfile
    SWAP_PRIORITY=10
    FSTAB_ENTRY=$mem_entry
    FSTAB_FILE=$mem_fstab_repair
    systemctl() { printf '%s\n' "$*" >> "$mem_fstab_reload_log"; }
    ensure_fstab_entry 2>&1
)
mem_repair_rc=$?
set -e
check_eq "existing fstab entry missing pri=10 is repaired successfully" "$mem_repair_rc" "0"
if [[ $mem_repair_out == *"Updated"* && $mem_repair_out == *"pri=10"* ]]; then
    pass "fstab repair reports the updated priority"
else
    fail "fstab repair reports the updated priority (got: $mem_repair_out)"
fi
check_eq "repaired fstab entry gains pri=10 without disturbing other lines" \
    "$(cat "$mem_fstab_repair")" \
    "UUID=test / btrfs defaults 0 0"$'\n'"${mem_swapfile} none swap defaults,pri=10 0 0"
if [[ -f "$mem_fstab_repair.bak-12-memory" ]] \
    && cmp -s "$mem_fstab_repair_orig" "$mem_fstab_repair.bak-12-memory"; then
    pass "repaired fstab entry keeps a backup of the original"
else
    fail "repaired fstab entry keeps a backup of the original"
fi
check_eq "repaired fstab entry reloads systemd units" \
    "$(cat "$mem_fstab_reload_log" 2>/dev/null || true)" "daemon-reload"
if [[ -z $(find "$WORK" -maxdepth 1 -name '.fstab.12-memory.*' -print -quit) ]]; then
    pass "repaired fstab entry leaves no temporary files"
else
    fail "repaired fstab entry leaves no temporary files"
fi

mem_fstab_wrong="$WORK/mem-fstab-wrong"
cat > "$mem_fstab_wrong" <<EOF
${mem_swapfile} none swap defaults,pri=5 0 0
EOF
if (
    DRY_RUN=0
    SWAPFILE=$mem_swapfile
    SWAP_PRIORITY=10
    FSTAB_ENTRY=$mem_entry
    FSTAB_FILE=$mem_fstab_wrong
    systemctl() { return 0; }
    ensure_fstab_entry
) >/dev/null 2>&1; then
    pass "existing fstab entry with a different priority is enforced"
else
    fail "existing fstab entry with a different priority is enforced"
fi
check_eq "wrong fstab priority is replaced with pri=10" \
    "$(cat "$mem_fstab_wrong")" \
    "${mem_swapfile} none swap defaults,pri=10 0 0"

mem_fstab_dry="$WORK/mem-fstab-dry"
cat > "$mem_fstab_dry" <<EOF
${mem_swapfile} none swap defaults 0 0
EOF
cp "$mem_fstab_dry" "$mem_fstab_dry.orig"
mem_dry_out=$(
    DRY_RUN=1
    SWAPFILE=$mem_swapfile
    SWAP_PRIORITY=10
    FSTAB_ENTRY=$mem_entry
    FSTAB_FILE=$mem_fstab_dry
    ensure_fstab_entry 2>&1
)
check_eq "dry-run fstab repair leaves the entry unchanged" \
    "$(cat "$mem_fstab_dry")" "$(cat "$mem_fstab_dry.orig")"
if [[ $mem_dry_out == *"[dry-run]"* && $mem_dry_out == *"pri=10"* \
    && ! -e "$mem_fstab_dry.bak-12-memory" ]]; then
    pass "dry-run reports the planned pri=10 repair without writing"
else
    fail "dry-run reports the planned pri=10 repair without writing (got: $mem_dry_out)"
fi

mem_fstab_fail="$WORK/mem-fstab-fail"
cat > "$mem_fstab_fail" <<EOF
UUID=test / btrfs defaults 0 0
${mem_swapfile} none swap defaults 0 0
EOF
cp "$mem_fstab_fail" "$mem_fstab_fail.orig"
set +e
mem_fail_out=$(
    DRY_RUN=0
    SWAPFILE=$mem_swapfile
    SWAP_PRIORITY=10
    FSTAB_ENTRY=$mem_entry
    FSTAB_FILE=$mem_fstab_fail
    systemctl() { return 0; }
    mv() { return 1; }
    ensure_fstab_entry 2>&1
)
mem_fail_rc=$?
set -e
if [[ $mem_fail_rc -ne 0 && $mem_fail_out == *"fstab"* ]]; then
    pass "fstab atomic replacement failure fails clearly"
else
    fail "fstab atomic replacement failure fails clearly (rc=$mem_fail_rc, out=$mem_fail_out)"
fi
check_eq "fstab atomic replacement failure leaves the original unchanged" \
    "$(cat "$mem_fstab_fail")" "$(cat "$mem_fstab_fail.orig")"
if [[ ! -e "$mem_fstab_fail.bak-12-memory" \
    && -z $(find "$WORK" -maxdepth 1 -name '.fstab.12-memory.*' -print -quit) ]]; then
    pass "fstab atomic replacement failure leaves no backup or temporary residue"
else
    fail "fstab atomic replacement failure leaves no backup or temporary residue"
fi

mem_fstab_bad="$WORK/mem-fstab-bad"
cat > "$mem_fstab_bad" <<EOF
${mem_swapfile} none swap
EOF
cp "$mem_fstab_bad" "$mem_fstab_bad.orig"
set +e
mem_bad_out=$(
    DRY_RUN=0
    SWAPFILE=$mem_swapfile
    SWAP_PRIORITY=10
    FSTAB_ENTRY=$mem_entry
    FSTAB_FILE=$mem_fstab_bad
    systemctl() { return 0; }
    ensure_fstab_entry 2>&1
)
mem_bad_rc=$?
set -e
if [[ $mem_bad_rc -ne 0 && $mem_bad_out == *"fstab"* ]]; then
    pass "malformed fstab swap entry fails clearly"
else
    fail "malformed fstab swap entry fails clearly (rc=$mem_bad_rc, out=$mem_bad_out)"
fi
check_eq "malformed fstab swap entry is left unchanged" \
    "$(cat "$mem_fstab_bad")" "$(cat "$mem_fstab_bad.orig")"

# ---------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
(( TESTS_FAILED == 0 ))
