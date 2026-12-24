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
printf '\n%d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
if (( TESTS_FAILED > 0 )); then
    exit 1
fi
