#!/usr/bin/env bash
# shellcheck disable=SC2034  # globals populated for the sourced audit implementation
# =============================================================================
#  test-audit-apps.sh — non-destructive tests for scripts/fedora/audit-apps.sh
#
#  Run as your normal user (no sudo, no network, no system changes):
#      bash tests/test-audit-apps.sh
#
#  Fake rpm/flatpak shims and fixture manifests/homes live under one mktemp
#  directory removed on exit.
# =============================================================================
set -euo pipefail

TEST_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/.." && pwd)"
AUDIT_SCRIPT="$REPO_ROOT/scripts/fedora/audit-apps.sh"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/offensive-box-setup-audit-tests.XXXXXX")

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

check_not_contains() {
    local desc=$1 haystack=$2 needle=$3
    if [[ $haystack != *"$needle"* ]]; then
        pass "$desc"
    else
        fail "$desc (unexpected: ${needle@Q})"
    fi
}

check_succeeds() {
    local desc=$1
    shift
    if "$@" >/dev/null 2>&1; then
        pass "$desc"
    else
        fail "$desc"
    fi
}

check_fails() {
    local desc=$1
    shift
    if "$@" >/dev/null 2>&1; then
        fail "$desc"
    else
        pass "$desc"
    fi
}

# -----------------------------------------------------------------------------
section "unit: manifest parsing and classification"
# -----------------------------------------------------------------------------
cat > "$WORK/unit-user.ini" <<'EOF'
# fixture user apps manifest
[rpm]
firefox
# a comment
discord

[flatpak]
com.example.One
com.example.Two

[hyprland]
Thunar
EOF

cat > "$WORK/unit-pentest.ini" <<'EOF'
[web]
ffuf

[external]
uv      sqlmap       sqlmap==1.10.12
go      httpx        github.com/projectdiscovery/httpx/cmd/httpx@v1.13.1
EOF

cat > "$WORK/unit-local.ini" <<'EOF'
[deps]
local-dep-rpm

[unit-local]
version=1.0.0
url=https://example.com/unit.tar.gz
sha256=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
bins=unit-bin one
desktops=unit.desktop
app_dirs=unitappdir
appimages=Unit.AppImage
system_bins=unit-sysbin
system_desktops=unit-sys.desktop
system_opt_dirs=unitopt
EOF

# Load script functions only (main is guarded).
FEDORA_AUDIT_USER_APPS="$WORK/unit-user.ini"
FEDORA_AUDIT_PENTEST="$WORK/unit-pentest.ini"
FEDORA_AUDIT_LOCAL_APPS="$WORK/unit-local.ini"
# shellcheck source=../scripts/fedora/audit-apps.sh
source "$AUDIT_SCRIPT"

init_static_sets
USER_APPS_FILE="$WORK/unit-user.ini"
PENTEST_FILE="$WORK/unit-pentest.ini"
LOCAL_APPS_FILE="$WORK/unit-local.ini"
collect_declared
load_local_manifest_ownership

check_eq "rpm section parsed" "$(section_pkgs "$WORK/unit-user.ini" rpm | tr '\n' ' ')" "firefox discord "
check_eq "flatpak section parsed" "${DECLARED_FLATPAKS[*]}" "com.example.One com.example.Two"
check_eq "external tools parsed" "${DECLARED_EXTERNAL_TOOLS[*]}" "sqlmap httpx"
check_eq "add-on rpm declared" "${DECLARED_RPM_SET[Thunar]:-}" "1"
check_eq "script-installed rpm declared" "${DECLARED_RPM_SET[code]:-}" "1"
check_eq "declared classification" "$(classify_desktop_pkg firefox firefox.src.rpm)" "declared"
check_eq "source-rpm subpackage classification" "$(classify_desktop_pkg foo-ui foo.src.rpm)" "extra"
DECLARED_SOURCE_RPMS["firefox.src.rpm"]=1
check_eq "source-rpm match classification" "$(classify_desktop_pkg foo-ui firefox.src.rpm)" "declared"
check_eq "workstation base classification" "$(classify_desktop_pkg gnome-shell gnome-shell.src.rpm)" "base"
check_eq "dependency-only classification" "$(classify_desktop_pkg xfce4-panel xfce4-panel.src.rpm)" "dep"
check_eq "undeclared classification" "$(classify_desktop_pkg wine-desktop wine.src.rpm)" "extra"

declare -A managed_bins=()
build_managed_local_bins managed_bins
check_eq "external tool marked managed" "${managed_bins[sqlmap]:-}" "1"
check_eq "kitty marked managed" "${managed_bins[kitty]:-}" "1"
check_eq "mitmdump marked managed" "${managed_bins[mitmdump]:-}" "1"
check_eq "unknown bin not managed" "${managed_bins[mycli]:-}" ""
check_eq "manifest local bin marked managed" "${managed_bins[unit-bin]:-}" "1"
check_eq "manifest local bins parsed" "${MANIFEST_LOCAL_BINS[*]}" "unit-bin one"
check_eq "manifest local desktop parsed" "${MANIFEST_LOCAL_DESKTOP_SET[unit.desktop]:-}" "1"
check_eq "manifest local app dir parsed" "${MANIFEST_LOCAL_APP_DIR_SET[unitappdir]:-}" "1"
check_eq "manifest local AppImage parsed" "${MANIFEST_LOCAL_APPIMAGE_SET[Unit.AppImage]:-}" "1"
check_eq "manifest system bin parsed" "${MANIFEST_SYSTEM_BIN_SET[unit-sysbin]:-}" "1"
check_eq "manifest system desktop parsed" "${MANIFEST_SYSTEM_DESKTOP_SET[unit-sys.desktop]:-}" "1"
check_eq "manifest system opt parsed" "${MANIFEST_SYSTEM_OPT_DIR_SET[unitopt]:-}" "1"
check_eq "local manifest deps declared" "${DECLARED_RPM_SET[local-dep-rpm]:-}" "1"

# -----------------------------------------------------------------------------
section "unit: local-apps manifest validation"
# -----------------------------------------------------------------------------
cat > "$WORK/invalid-ownership-only.ini" <<'EOF'
[owned-only]
bins=orphan-bin
EOF
cat > "$WORK/invalid-no-sha.ini" <<'EOF'
[app]
version=1.0.0
bins=app
EOF
cat > "$WORK/invalid-url-pin.ini" <<'EOF'
[app]
version=1.0.0
script_url=https://example.com/app.sh
sha256=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
EOF
cat > "$WORK/invalid-sha-format.ini" <<'EOF'
[app]
version=1.0.0
sha256=not-a-sha256
EOF
cat > "$WORK/invalid-deps.ini" <<'EOF'
[deps]
pkg=1.0
EOF
cat > "$WORK/invalid-bare-line.ini" <<'EOF'
[app]
version=1.0.0
sha256=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
bare-line
EOF

check_fails "manifest validation rejects ownership-only section" \
    local_apps_validate_manifest "$WORK/invalid-ownership-only.ini"
check_fails "manifest validation rejects missing SHA-256 pin" \
    local_apps_validate_manifest "$WORK/invalid-no-sha.ini"
check_fails "manifest validation rejects URL without matching SHA-256" \
    local_apps_validate_manifest "$WORK/invalid-url-pin.ini"
check_fails "manifest validation rejects malformed SHA-256" \
    local_apps_validate_manifest "$WORK/invalid-sha-format.ini"
check_fails "manifest validation rejects key=value in [deps]" \
    local_apps_validate_manifest "$WORK/invalid-deps.ini"
check_fails "manifest validation rejects bare lines in app sections" \
    local_apps_validate_manifest "$WORK/invalid-bare-line.ini"
check_succeeds "unit local manifest validates" \
    local_apps_validate_manifest "$WORK/unit-local.ini"
check_succeeds "repo local manifest validates" \
    local_apps_validate_manifest "$REPO_ROOT/manifests/fedora-local-apps.ini"

local_manifest="$REPO_ROOT/manifests/fedora-local-apps.ini"
local_installer="$REPO_ROOT/lib/fedora/local-apps-install.sh"
local_verify="$REPO_ROOT/scripts/fedora/99-verify.sh"
check_fails "host-rename-helper section removed" \
    grep -q '^\[host-rename-helper\]$' "$local_manifest"
for dead_key in main_bin appimage_backup install_dir appimage desktop; do
    check_fails "local manifest has no dead key: $dead_key" \
        grep -qE "^${dead_key}=" "$local_manifest"
done
check_fails "local manifest does not own T3 backup AppImage" \
    grep -q 'T3-Code\.AppImage\.bak' "$local_manifest"
check_eq "T3 AppImage ownership field" \
    "$(local_app_get "$local_manifest" t3-code appimages)" "T3-Code.AppImage"
pi_version=$(local_app_get "$local_manifest" pi version)
pi_metadata_url=$(local_app_get "$local_manifest" pi metadata_url)
check_eq "Pi metadata URL is versioned (not mutable /latest)" \
    "${pi_metadata_url##*/}" "$pi_version"
check_contains "local [deps] includes python3-gobject" \
    "$(section_pkgs "$local_manifest" deps)" "python3-gobject"
check_contains "local [deps] includes gtk4" \
    "$(section_pkgs "$local_manifest" deps)" "gtk4"
for ownership_key in bins desktops app_dirs appimages \
    system_bins system_desktops system_opt_dirs; do
    check_succeeds "installer consumes ownership key: $ownership_key" \
        grep -q "$ownership_key" "$local_installer"
    check_succeeds "verification consumes ownership key: $ownership_key" \
        grep -q "$ownership_key" "$local_verify"
done

# -----------------------------------------------------------------------------
section "unit: desktop entry helpers"
# -----------------------------------------------------------------------------
cat > "$WORK/app.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=My App
Exec="/opt/my app/mybin" --flag %U
EOF
cat > "$WORK/hidden.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Hidden Helper
Exec=/usr/bin/helper
NoDisplay=true
EOF
cat > "$WORK/distrobox.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Debian
Exec=/usr/bin/distrobox enter  debian
TryExec=/usr/bin/distrobox
Categories=Distrobox;System;Utility;
EOF
cat > "$WORK/exported.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Exported App
Exec=distrobox enter debian -- /usr/bin/app %U
EOF

check_eq "desktop Name parsed" "$(desktop_entry_name "$WORK/app.desktop")" "My App"
check_eq "desktop Exec binary parsed" "$(desktop_entry_exec_bin "$WORK/app.desktop")" "mybin"
check_eq "visible entry not hidden" "$(desktop_entry_is_hidden "$WORK/app.desktop" && echo yes || echo no)" "no"
check_eq "NoDisplay entry hidden" "$(desktop_entry_is_hidden "$WORK/hidden.desktop" && echo yes || echo no)" "yes"
check_eq "Distrobox container entry detected" "$(desktop_entry_is_distrobox "$WORK/distrobox.desktop" && echo yes || echo no)" "yes"
check_eq "Distrobox exported app entry detected" "$(desktop_entry_is_distrobox "$WORK/exported.desktop" && echo yes || echo no)" "yes"
check_eq "regular entry not Distrobox" "$(desktop_entry_is_distrobox "$WORK/app.desktop" && echo yes || echo no)" "no"

# -----------------------------------------------------------------------------
section "integration: fake rpm/flatpak + fixture home"
# -----------------------------------------------------------------------------
mkdir -p "$WORK/bin" "$WORK/fixture" "$WORK/sysdesktop" "$WORK/sysbin" "$WORK/opt/manifestopt" "$WORK/opt/unownedopt"
mkdir -p "$WORK/home/.local/share/applications" "$WORK/home/.local/bin"
mkdir -p "$WORK/home/.local/opt/myappdir" "$WORK/home/.local/opt/manifestdir" "$WORK/home/.local/opt/burpsuite" "$WORK/home/Applications"

cat > "$WORK/bin/rpm" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
fixture=${FAKE_RPM_DIR:?}
mode=$1
shift
printf '' >/dev/null
fmt=""
files=()
while (($#)); do
    case $1 in
        --qf) fmt=$2; shift 2 ;;
        --)   shift; while (($#)); do files+=("$1"); shift; done ;;
        *)    files+=("$1"); shift ;;
    esac
done
case $mode in
    -qa)
        cat "$fixture/installed.txt"
        ;;
    -q)
        for name in "${files[@]}"; do
            row=$(awk -F'\t' -v n="$name" '$1 == n { print $1 "\t" $2; found=1; exit } END { exit !found }' \
                "$fixture/sources.tsv" || true)
            if [[ -n $row ]]; then
                printf '%s\n' "$row"
            else
                printf 'package %s is not installed\n' "$name"
            fi
        done
        ;;
    -qf)
        unowned=0
        for path in "${files[@]}"; do
            row=$(awk -F'\t' -v p="$path" '$1 == p { print $2 "\t" $3 "\t" $4; found=1; exit } END { exit !found }' \
                "$fixture/desktop-owners.tsv" || true)
            if [[ -n $row ]]; then
                printf '%s\n' "$row"
            else
                printf 'file %s is not owned by any package\n' "$path"
                unowned=1
            fi
        done
        (( unowned == 0 ))
        ;;
    *)
        echo "unexpected rpm mode: $mode" >&2
        exit 1
        ;;
esac
EOF
chmod +x "$WORK/bin/rpm"

cat > "$WORK/bin/flatpak" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
fixture=${FAKE_RPM_DIR:?}
if [[ ${1:-} == list ]]; then
    cat "$fixture/flatpaks.tsv"
else
    echo "unexpected flatpak args: $*" >&2
    exit 1
fi
EOF
chmod +x "$WORK/bin/flatpak"

cat > "$WORK/int-user.ini" <<'EOF'
[rpm]
firefox
missing-core

[flatpak]
com.declared.App
com.missing.App

[hyprland]
Thunar
EOF

cat > "$WORK/int-pentest.ini" <<'EOF'
[web]
ffuf

[external]
uv      sqlmap       sqlmap==1.10.12
go      gf           github.com/tomnomnom/gf@v0.0.0-20200618134122-dcd4c361f9f5
EOF

cat > "$WORK/int-local.ini" <<'EOF'
[managed-local]
version=1.2.3
sha256=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
bins=manifest-bin
desktops=manifest.desktop
app_dirs=manifestdir
appimages=Managed.AppImage
system_bins=manifest-sysbin
system_desktops=managed-sys.desktop
system_opt_dirs=manifestopt
EOF

cat > "$WORK/fixture/installed.txt" <<'EOF'
firefox
code
Thunar
xfce4-panel
gnome-shell
gnome-extensions-app
EOF

cat > "$WORK/fixture/sources.tsv" <<EOF
firefox	firefox.src.rpm
code	code.src.rpm
Thunar	Thunar.src.rpm
xfce4-panel	xfce4-panel.src.rpm
gnome-shell	gnome-shell.src.rpm
gnome-extensions-app	gnome-extensions-app.src.rpm
EOF

for f in firefox thunar xfce-panel shell extensions; do
    : > "$WORK/sysdesktop/$f.desktop"
done
: > "$WORK/sysdesktop/unowned.desktop"
: > "$WORK/sysdesktop/managed-sys.desktop"
cat > "$WORK/fixture/desktop-owners.tsv" <<EOF
$WORK/sysdesktop/firefox.desktop	firefox	firefox.src.rpm	Fedora Project
$WORK/sysdesktop/thunar.desktop	Thunar	Thunar.src.rpm	Fedora Project
$WORK/sysdesktop/xfce-panel.desktop	xfce4-panel	xfce4-panel.src.rpm	Fedora Project
$WORK/sysdesktop/shell.desktop	gnome-shell	gnome-shell.src.rpm	Fedora Project
$WORK/sysdesktop/extensions.desktop	gnome-extensions-app	gnome-extensions-app.src.rpm	Fedora Project
EOF

cat > "$WORK/fixture/flatpaks.tsv" <<'EOF'
com.declared.App	system	flathub
com.extra.App	user	flathub
EOF

python3 - "$WORK/fixture/history.sqlite" <<'PY'
import sqlite3
import sys

con = sqlite3.connect(sys.argv[1])
cur = con.cursor()
cur.executescript(
    """
    CREATE TABLE trans (id INTEGER PRIMARY KEY, description TEXT, state_id INTEGER);
    CREATE TABLE trans_state (id INTEGER PRIMARY KEY, name TEXT);
    CREATE TABLE trans_item (id INTEGER PRIMARY KEY, trans_id INTEGER, item_id INTEGER, action_id INTEGER, reason_id INTEGER, state_id INTEGER);
    CREATE TABLE rpm (item_id INTEGER, name_id INTEGER);
    CREATE TABLE pkg_name (id INTEGER PRIMARY KEY, name TEXT);
    CREATE TABLE trans_item_action (id INTEGER PRIMARY KEY, name TEXT);
    CREATE TABLE trans_item_reason (id INTEGER PRIMARY KEY, name TEXT);
    """
)
cur.executemany("INSERT INTO trans_state VALUES (?, ?)", [(1, "Started"), (2, "Ok"), (3, "Error")])
cur.executemany(
    "INSERT INTO trans_item_action VALUES (?, ?)",
    [(1, "Install"), (2, "Upgrade"), (3, "Downgrade"), (4, "Reinstall"), (5, "Remove"), (6, "Replaced"), (7, "Reason Change")],
)
cur.executemany(
    "INSERT INTO trans_item_reason VALUES (?, ?)",
    [(0, "None"), (1, "Dependency"), (2, "User"), (3, "Clean"), (4, "Weak Dependency"), (5, "Group"), (6, "External User")],
)
transactions = [
    (1, "dnf5 --config /kiwi_dnf5.config install base", 2),
    (2, "dnf install manual-tool", 2),
    (3, "dnf install removed-tool", 2),
    (4, "dnf remove removed-tool", 2),
    (5, "dnf install kernel", 2),
    (6, "dnf install external-manual", 2),
    (7, "dnf install dep-pkg", 2),
]
cur.executemany("INSERT INTO trans VALUES (?, ?, ?)", transactions)
rows = [
    (1, 1, "base-image-pkg", 1, 2),
    (2, 2, "firefox", 1, 2),
    (2, 3, "manual-tool", 1, 2),
    (3, 4, "removed-tool", 1, 2),
    (4, 5, "removed-tool", 5, 1),
    (5, 6, "kernel-core", 1, 2),
    (6, 7, "external-manual", 1, 6),
    (7, 8, "dep-pkg", 1, 1),
]
names = sorted({row[2] for row in rows})
name_ids = {name: i + 1 for i, name in enumerate(names)}
for name, nid in name_ids.items():
    cur.execute("INSERT INTO pkg_name VALUES (?, ?)", (nid, name))
for i, (trans_id, item_id, name, action_id, reason_id) in enumerate(rows, start=1):
    cur.execute("INSERT INTO trans_item VALUES (?, ?, ?, ?, ?, ?)", (i, trans_id, item_id, action_id, reason_id, 1))
    cur.execute("INSERT INTO rpm VALUES (?, ?)", (item_id, name_ids[name]))
con.commit()
con.close()
PY

cat > "$WORK/home/.local/share/applications/myapp.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=My App
Exec=myapp %U
EOF
cat > "$WORK/home/.local/share/applications/hidden.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Hidden
Exec=/usr/bin/helper
NoDisplay=true
EOF
cat > "$WORK/home/.local/share/applications/wine-extension-test.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Wine Helper
Exec=wine start %f
EOF
cat > "$WORK/home/.local/share/applications/debian.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Debian
Exec=/usr/bin/distrobox enter  debian
TryExec=/usr/bin/distrobox
Categories=Distrobox;System;Utility;
EOF
: > "$WORK/home/.local/share/applications/skipme.desktop"
printf '[Desktop Entry]\nName=Skipped\nExec=kitty\n' > "$WORK/home/.local/share/applications/skipme.desktop"
for b in mycli kitty sqlmap; do
    printf '#!/bin/sh\n' > "$WORK/home/.local/bin/$b"
    chmod +x "$WORK/home/.local/bin/$b"
done
: > "$WORK/home/Applications/My.AppImage"
: > "$WORK/home/Applications/Managed.AppImage"
printf '[Desktop Entry]\nName=Managed Manifest App\nExec=manifest-bin\n' \
    > "$WORK/home/.local/share/applications/manifest.desktop"
printf '#!/bin/sh\n' > "$WORK/home/.local/bin/manifest-bin"
chmod +x "$WORK/home/.local/bin/manifest-bin"
for b in manifest-sysbin unowned-sysbin; do
    printf '#!/bin/sh\n' > "$WORK/sysbin/$b"
    chmod +x "$WORK/sysbin/$b"
done

run_audit() {
    HOME="$WORK/home" \
    PATH="$WORK/bin:$PATH" \
    FAKE_RPM_DIR="$WORK/fixture" \
    FEDORA_AUDIT_USER_APPS="$WORK/int-user.ini" \
    FEDORA_AUDIT_PENTEST="$WORK/int-pentest.ini" \
    FEDORA_AUDIT_LOCAL_APPS="$WORK/int-local.ini" \
    AUDIT_SYSTEM_DESKTOP_DIRS="$WORK/sysdesktop" \
    AUDIT_OPT_DIR="$WORK/opt" \
    AUDIT_SYSTEM_BIN_DIR="$WORK/sysbin" \
    FEDORA_AUDIT_HISTORY_DB="${FEDORA_AUDIT_HISTORY_DB:-$WORK/fixture/history.sqlite}" \
    "$@"
}

set +e
audit_out=$(run_audit bash "$AUDIT_SCRIPT" 2>&1)
audit_rc=$?
set -e
check_eq "audit exits 0 by default" "$audit_rc" "0"
check_contains "undeclared rpm desktop app reported" "$audit_out" "gnome-extensions-app"
check_contains "undeclared user-installed rpm reported" "$audit_out" "manual-tool"
check_contains "undeclared external-user rpm reported" "$audit_out" "external-manual"
check_not_contains "image-build package ignored" "$audit_out" "base-image-pkg"
check_not_contains "dependency package ignored" "$audit_out" "dep-pkg"
check_not_contains "removed package ignored" "$audit_out" "removed-tool"
check_not_contains "kernel package ignored" "$audit_out" "kernel-core"
check_contains "missing external tool section" "$audit_out" "declared [external] tool(s) missing from ~/.local/bin:"
check_contains "missing external tool reported" "$audit_out" "  - gf"
check_contains "undeclared flatpak reported" "$audit_out" "com.extra.App (user, flathub)"
check_contains "missing declared flatpak reported" "$audit_out" "Declared Flatpak apps not installed (1):"
check_contains "missing declared flatpak name" "$audit_out" "  - com.missing.App"
check_contains "unmanaged desktop entry reported" "$audit_out" "My App (myapp.desktop)"
check_contains "unmanaged system desktop entry reported" "$audit_out" "unowned.desktop"
check_contains "unmanaged app dir reported" "$audit_out" "myappdir"
check_contains "unmanaged opt dir reported" "$audit_out" "unownedopt"
check_contains "unmanaged AppImage reported" "$audit_out" "My.AppImage"
check_contains "unmanaged local bin reported" "$audit_out" "mycli"
check_contains "unmanaged system bin reported" "$audit_out" "  - unowned-sysbin"
check_contains "missing core package reported" "$audit_out" "missing-core"
check_not_contains "declared rpm not flagged" "$audit_out" "firefox"
check_not_contains "declared addon not flagged" "$audit_out" "Thunar"
check_not_contains "base desktop ignored" "$audit_out" "gnome-shell"
check_not_contains "dependency-only ignored" "$audit_out" "xfce4-panel"
check_not_contains "managed local kitty not flagged" "$audit_out" "  - kitty"
check_not_contains "managed external sqlmap not flagged" "$audit_out" "  - sqlmap"
check_not_contains "hidden desktop entry ignored" "$audit_out" "Hidden"
check_not_contains "wine extension entry ignored" "$audit_out" "wine-extension-test"
check_not_contains "distrobox entry ignored" "$audit_out" "Debian (debian.desktop)"
check_not_contains "manifest local bin not flagged" "$audit_out" "  - manifest-bin"
check_not_contains "manifest local desktop not flagged" "$audit_out" "Managed Manifest App"
check_not_contains "manifest local app dir not flagged" "$audit_out" "  - $WORK/home/.local/opt/manifestdir"
check_not_contains "manifest local AppImage not flagged" "$audit_out" "Managed.AppImage"
check_not_contains "manifest system bin not flagged" "$audit_out" "  - manifest-sysbin"
check_not_contains "manifest system desktop not flagged" "$audit_out" "managed-sys.desktop"
check_not_contains "manifest system opt not flagged" "$audit_out" "  - $WORK/opt/manifestopt"
check_contains "manifest coverage summary shown" "$audit_out" "Manifest-managed local apps: bins=1 desktops=1 app_dirs=1 appimages=1"
check_contains "manifest system coverage shown" "$audit_out" "Manifest-managed system entries: bins=1 desktops=1 opt_dirs=1"

check_fails "audit --strict fails on drift" run_audit bash "$AUDIT_SCRIPT" --strict

set +e
skip_out=$(run_audit bash "$AUDIT_SCRIPT" --no-flatpak --no-local 2>&1)
skip_rc=$?
set -e
check_eq "audit --no-flatpak --no-local exits 0" "$skip_rc" "0"
check_contains "flatpak skipped message" "$skip_out" "Skipped (--no-flatpak)."
check_contains "local skipped message" "$skip_out" "Skipped (--no-local)."

set +e
nohist_out=$(FEDORA_AUDIT_HISTORY_DB="$WORK/missing-history.sqlite" run_audit bash "$AUDIT_SCRIPT" 2>&1)
nohist_rc=$?
set -e
check_eq "audit without history DB exits 0" "$nohist_rc" "0"
check_contains "history unavailable message" "$nohist_out" "dnf5 transaction history not readable — skipped."

check_succeeds "audit --help exits 0" bash "$AUDIT_SCRIPT" --help

# -----------------------------------------------------------------------------
section "unit: local-apps installer contracts"
# -----------------------------------------------------------------------------

# shellcheck source=../lib/fedora/local-apps-install.sh
source "$REPO_ROOT/lib/fedora/local-apps-install.sh"

TARGET_USER=$(id -un)
TARGET_GROUP=$(id -gn)
TARGET_UID=$(id -u)
DRY_RUN=0
CURRENT_LOG=""

codex_src="$WORK/codex-src"
mkdir -p "$codex_src/bin" "$codex_src/codex-path" "$codex_src/codex-resources"
printf '{"name":"codex-test"}\n' > "$codex_src/codex-package.json"
printf '#!/bin/sh\nexit 0\n' > "$codex_src/bin/codex"
printf '#!/bin/sh\nexit 0\n' > "$codex_src/bin/codex-code-mode-host"
printf '#!/bin/sh\nexit 0\n' > "$codex_src/bin/codex-exec-server"
printf '#!/bin/sh\nexit 0\n' > "$codex_src/codex-path/rg"
printf '#!/bin/sh\nexit 0\n' > "$codex_src/codex-resources/bwrap"
codex_bin_sha=$(sha256sum "$codex_src/bin/codex" | awk '{print $1}')

cat > "$WORK/codex-test.ini" <<EOF
[codex]
version=9.9.9
target=x86_64-unknown-linux-musl
url=https://example.invalid/codex.tar.gz
sha256=$(printf '%064d' 0)
binary_sha256=$codex_bin_sha
install_rel=.codex/packages/standalone
bins=codex
EOF

tar -C "$codex_src" -czf "$WORK/codex-full.tar.gz" \
    codex-package.json bin codex-path codex-resources

make_codex_archive() {
    local out=$1 omit=${2:-} tmp
    tmp=$(mktemp -d "$WORK/codex-variant.XXXXXX")
    cp -a "$codex_src/." "$tmp/"
    if [[ -n $omit ]]; then
        rm -f -- "$tmp/$omit"
    fi
    tar -C "$tmp" -czf "$out" codex-package.json bin codex-path codex-resources
    rm -rf -- "$tmp"
}
make_codex_archive "$WORK/codex-missing-exec.tar.gz" bin/codex-exec-server
make_codex_archive "$WORK/codex-missing-bwrap.tar.gz" codex-resources/bwrap

make_codex_installed_fixture() {
    local home=$1 omit=${2:-} standalone release
    standalone="$home/.codex/packages/standalone"
    release="$standalone/releases/9.9.9-x86_64-unknown-linux-musl"
    mkdir -p "$release/bin" "$release/codex-path" "$release/codex-resources" \
        "$home/.local/bin"
    printf '{"name":"codex-test"}\n' > "$release/codex-package.json"
    install -m 0755 "$codex_src/bin/codex" "$release/bin/codex"
    install -m 0755 "$codex_src/bin/codex-code-mode-host" "$release/bin/codex-code-mode-host"
    install -m 0755 "$codex_src/bin/codex-exec-server" "$release/bin/codex-exec-server"
    install -m 0755 "$codex_src/codex-path/rg" "$release/codex-path/rg"
    install -m 0755 "$codex_src/codex-resources/bwrap" "$release/codex-resources/bwrap"
    if [[ -n $omit ]]; then
        rm -f -- "$release/$omit"
    fi
    ln -s bin/codex "$release/codex"
    ln -s "$release" "$standalone/current"
    ln -s "$standalone/current/bin/codex" "$home/.local/bin/codex"
}

codex_fixture_ok="$WORK/codex-installed-ok"
make_codex_installed_fixture "$codex_fixture_ok"
codex_standalone_ok="$codex_fixture_ok/.codex/packages/standalone"
codex_release_ok="$codex_standalone_ok/releases/9.9.9-x86_64-unknown-linux-musl"
check_succeeds "codex_installed accepts a complete release tree" \
    codex_installed "$codex_standalone_ok" "$codex_release_ok" "$codex_bin_sha" \
    "$codex_standalone_ok/current" "$codex_fixture_ok/.local/bin/codex"

codex_fixture_no_exec="$WORK/codex-installed-no-exec"
make_codex_installed_fixture "$codex_fixture_no_exec" bin/codex-exec-server
codex_standalone_no_exec="$codex_fixture_no_exec/.codex/packages/standalone"
codex_release_no_exec="$codex_standalone_no_exec/releases/9.9.9-x86_64-unknown-linux-musl"
check_fails "codex_installed rejects a release missing codex-exec-server" \
    codex_installed "$codex_standalone_no_exec" "$codex_release_no_exec" "$codex_bin_sha" \
    "$codex_standalone_no_exec/current" "$codex_fixture_no_exec/.local/bin/codex"

codex_fixture_no_bwrap="$WORK/codex-installed-no-bwrap"
make_codex_installed_fixture "$codex_fixture_no_bwrap" codex-resources/bwrap
codex_standalone_no_bwrap="$codex_fixture_no_bwrap/.codex/packages/standalone"
codex_release_no_bwrap="$codex_standalone_no_bwrap/releases/9.9.9-x86_64-unknown-linux-musl"
check_fails "codex_installed rejects a release missing codex-resources/bwrap" \
    codex_installed "$codex_standalone_no_bwrap" "$codex_release_no_bwrap" "$codex_bin_sha" \
    "$codex_standalone_no_bwrap/current" "$codex_fixture_no_bwrap/.local/bin/codex"

run_codex_install() {
    local home=$1 archive=$2
    (
        TARGET_USER=$(id -un)
        TARGET_GROUP=$(id -gn)
        TARGET_UID=$(id -u)
        TARGET_HOME=$home
        LOCAL_APPS_FILE="$WORK/codex-test.ini"
        DRY_RUN=0
        CACHE_DIR="$home/.cache/fedora-local-apps"
        codex_test_archive=$archive
        fetch_verified() {
            mkdir -p "$(dirname "$3")"
            cp -- "$codex_test_archive" "$3"
        }
        install_codex
    )
}

codex_full_home="$WORK/codex-full-home"
mkdir -p "$codex_full_home"
if run_codex_install "$codex_full_home" "$WORK/codex-full.tar.gz" \
    > "$WORK/codex-install.out" 2>&1; then
    pass "codex install accepts an archive with exec-server and bwrap"
else
    fail "codex install accepts an archive with exec-server and bwrap"
fi
check_contains "codex install reports the installed release" \
    "$(cat "$WORK/codex-install.out")" "Installed Codex CLI 9.9.9"
codex_full_release="$codex_full_home/.codex/packages/standalone/releases/9.9.9-x86_64-unknown-linux-musl"
if [[ -x $codex_full_release/bin/codex-exec-server \
    && -x $codex_full_release/codex-resources/bwrap ]]; then
    pass "codex install marks exec-server and bwrap executable"
else
    fail "codex install marks exec-server and bwrap executable"
fi
codex_rerun_out=$(run_codex_install "$codex_full_home" "$WORK/codex-full.tar.gz" 2>&1)
check_contains "codex install rerun is idempotent" "$codex_rerun_out" "already installed"

codex_missing_exec_home="$WORK/codex-missing-exec-home"
mkdir -p "$codex_missing_exec_home"
check_fails "codex install rejects an archive missing bin/codex-exec-server" \
    run_codex_install "$codex_missing_exec_home" "$WORK/codex-missing-exec.tar.gz"
if [[ ! -e $codex_missing_exec_home/.codex/packages/standalone/releases/9.9.9-x86_64-unknown-linux-musl ]] \
    && ! find "$codex_missing_exec_home/.codex/packages/standalone" \
        -maxdepth 1 -name '.staging.*' -print -quit 2>/dev/null | grep -q .; then
    pass "codex install missing exec-server leaves no release or staging tree"
else
    fail "codex install missing exec-server leaves no release or staging tree"
fi

codex_missing_bwrap_home="$WORK/codex-missing-bwrap-home"
mkdir -p "$codex_missing_bwrap_home"
check_fails "codex install rejects an archive missing codex-resources/bwrap" \
    run_codex_install "$codex_missing_bwrap_home" "$WORK/codex-missing-bwrap.tar.gz"
if [[ ! -e $codex_missing_bwrap_home/.codex/packages/standalone/releases/9.9.9-x86_64-unknown-linux-musl ]] \
    && ! find "$codex_missing_bwrap_home/.codex/packages/standalone" \
        -maxdepth 1 -name '.staging.*' -print -quit 2>/dev/null | grep -q .; then
    pass "codex install missing bwrap leaves no release or staging tree"
else
    fail "codex install missing bwrap leaves no release or staging tree"
fi

# -----------------------------------------------------------------------------
section "unit: local-app packaging details"
# -----------------------------------------------------------------------------

gtk4_script_src="$WORK/gtk4-theme-switcher-script"
gtk4_desktop_src="$WORK/gtk4-theme-switcher.desktop"
printf '#!/bin/sh\nexit 0\n' > "$gtk4_script_src"
printf '[Desktop Entry]\nName=GTK4 Theme Switcher\n' > "$gtk4_desktop_src"
gtk4_script_sha=$(sha256sum "$gtk4_script_src" | awk '{print $1}')
gtk4_desktop_sha=$(sha256sum "$gtk4_desktop_src" | awk '{print $1}')
cat > "$WORK/gtk4-test.ini" <<EOF
[gnome-gtk4-theme-switcher]
version=testver
script_url=$gtk4_script_src
script_sha256=$gtk4_script_sha
desktop_url=$gtk4_desktop_src
desktop_sha256=$gtk4_desktop_sha
bins=gnome-theme-switcher
desktops=org.gnome.GTK4ThemeSwitcher.desktop
EOF
gtk4_home="$WORK/gtk4-home"
mkdir -p "$gtk4_home/.local/bin" "$gtk4_home/.local/share/applications"
if (
    TARGET_USER=$(id -un)
    TARGET_GROUP=$(id -gn)
    TARGET_UID=$(id -u)
    TARGET_HOME=$gtk4_home
    LOCAL_APPS_FILE="$WORK/gtk4-test.ini"
    CACHE_DIR="$WORK/gtk4-cache"
    DRY_RUN=0
    CURRENT_LOG=""
    fetch_verified() {
        mkdir -p "$CACHE_DIR"
        cp -- "$1" "$3"
    }
    install_gnome_gtk4_theme_switcher
) > "$WORK/gtk4-install.out" 2>&1; then
    pass "GTK4 theme switcher installs script and desktop entry"
else
    fail "GTK4 theme switcher installs script and desktop entry (output: $(cat "$WORK/gtk4-install.out" 2>/dev/null || true))"
fi
gtk4_script_dest="$gtk4_home/.local/bin/gnome-theme-switcher"
gtk4_desktop_dest="$gtk4_home/.local/share/applications/org.gnome.GTK4ThemeSwitcher.desktop"
if [[ -f $gtk4_desktop_dest && ! -L $gtk4_desktop_dest ]]; then
    check_eq "GTK4 theme switcher desktop entry is mode 0644" \
        "$(stat -c %a "$gtk4_desktop_dest")" "644"
else
    fail "GTK4 theme switcher desktop entry is mode 0644 (missing)"
fi
if [[ -f $gtk4_script_dest && ! -L $gtk4_script_dest ]]; then
    check_eq "GTK4 theme switcher script is mode 0755" \
        "$(stat -c %a "$gtk4_script_dest")" "755"
else
    fail "GTK4 theme switcher script is mode 0755 (missing)"
fi

t3_weird_home="$WORK/t3 home 'quote' \"double\" \$dollar \`tick\` ;&*?[x]"
t3_appimage="T3'\"\$x;\`tick\`&*?[q].AppImage"
mkdir -p "$t3_weird_home/.t3/runtime/versions/0.1.17" \
    "$t3_weird_home/Applications" "$t3_weird_home/.local/bin" \
    "$t3_weird_home/.local/share/applications" "$t3_weird_home/.config/systemd/user"
cat > "$t3_weird_home/.t3/runtime/versions/0.1.17/t3" <<'EOF'
#!/bin/sh
if [ -n "${T3_TEST_LOG:-}" ]; then
    {
        printf 'ARG=%s\n' "$@"
    } > "$T3_TEST_LOG"
fi
EOF
cat > "$t3_weird_home/Applications/$t3_appimage" <<'EOF'
#!/bin/sh
if [ -n "${T3_TEST_LOG:-}" ]; then
    {
        printf 'T3CODE_HOME=%s\n' "${T3CODE_HOME-}"
        printf 'ARGCOUNT=%s\n' "$#"
        printf 'ARG=%s\n' "$@"
    } > "$T3_TEST_LOG"
fi
EOF
chmod 0755 "$t3_weird_home/.t3/runtime/versions/0.1.17/t3" \
    "$t3_weird_home/Applications/$t3_appimage"
cat > "$WORK/t3-test.ini" <<EOF
[t3-code]
version=0.1.17
service=t3code.service
bins=t3 t3code-desktop
desktops=t3code.desktop
appimages=$t3_appimage
EOF
if (
    TARGET_USER=$(id -un)
    TARGET_GROUP=$(id -gn)
    TARGET_UID=$(id -u)
    TARGET_HOME=$t3_weird_home
    LOCAL_APPS_FILE="$WORK/t3-test.ini"
    DRY_RUN=0
    CURRENT_LOG=""
    systemctl() { return 0; }
    install_t3_config
) > "$WORK/t3-config.out" 2>&1; then
    pass "T3 wrapper generation succeeds with a metacharacter path"
else
    fail "T3 wrapper generation succeeds with a metacharacter path (output: $(cat "$WORK/t3-config.out" 2>/dev/null || true))"
fi
t3_cli_wrapper="$t3_weird_home/.local/bin/t3"
t3_desktop_wrapper="$t3_weird_home/.local/bin/t3code-desktop"
t3_cli_log="$WORK/t3-cli.log"
if T3_TEST_LOG="$t3_cli_log" "$t3_cli_wrapper" "arg one" 'arg$two' 'arg;three' \
    > "$WORK/t3-cli-run.out" 2>&1; then
    pass "T3 CLI wrapper executes with a metacharacter TARGET_HOME"
else
    fail "T3 CLI wrapper executes with a metacharacter TARGET_HOME (output: $(cat "$WORK/t3-cli-run.out" 2>/dev/null || true))"
fi
check_eq "T3 CLI wrapper preserves arguments with spaces and metacharacters" \
    "$(cat "$t3_cli_log" 2>/dev/null || true)" \
    $'ARG=arg one\nARG=arg$two\nARG=arg;three'

t3_desktop_log="$WORK/t3-desktop.log"
if env -u T3CODE_HOME T3_TEST_LOG="$t3_desktop_log" "$t3_desktop_wrapper" \
    "a b" 'c$d' > "$WORK/t3-desktop-run.out" 2>&1; then
    pass "T3 desktop wrapper executes with metacharacter TARGET_HOME and appimage"
else
    fail "T3 desktop wrapper executes with metacharacter TARGET_HOME and appimage (output: $(cat "$WORK/t3-desktop-run.out" 2>/dev/null || true))"
fi
check_eq "T3 desktop wrapper sets its default T3CODE_HOME and preserves arguments" \
    "$(cat "$t3_desktop_log" 2>/dev/null || true)" \
    "T3CODE_HOME=$t3_weird_home/.t3-desktop"$'\nARGCOUNT=2\nARG=a b\nARG=c$d'
t3_desktop_preset_log="$WORK/t3-desktop-preset.log"
if T3CODE_HOME="/preset home" T3_TEST_LOG="$t3_desktop_preset_log" \
    "$t3_desktop_wrapper" "x" > "$WORK/t3-desktop-preset.out" 2>&1; then
    pass "T3 desktop wrapper executes with a preset T3CODE_HOME"
else
    fail "T3 desktop wrapper executes with a preset T3CODE_HOME (output: $(cat "$WORK/t3-desktop-preset.out" 2>/dev/null || true))"
fi
check_eq "T3 desktop wrapper honors a preset T3CODE_HOME" \
    "$(head -n 1 "$t3_desktop_preset_log" 2>/dev/null || true)" \
    "T3CODE_HOME=/preset home"

pi_entrypoint="$t3_weird_home/.local/bin/pi \"quoted\" \\backslash"
pi_json=$(pi_managed_json_body "$pi_entrypoint")
if pi_json_path=$(printf '%s\n' "$pi_json" | python3 -c '
import json
import sys

data = json.load(sys.stdin)
assert data["kind"] == "pi-managed-install"
assert data["entrypoint"]["type"] == "symlink"
print(data["entrypoint"]["path"], end="")
' "$pi_entrypoint" 2>/dev/null); then
    pass "Pi managed-install JSON remains valid with quotes/backslashes in entrypoint"
    check_eq "Pi managed-install JSON preserves the entrypoint path" \
        "$pi_json_path" "$pi_entrypoint"
else
    fail "Pi managed-install JSON remains valid with quotes/backslashes in entrypoint (got: $pi_json)"
fi

# -----------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
if (( TESTS_FAILED > 0 )); then
    exit 1
fi
