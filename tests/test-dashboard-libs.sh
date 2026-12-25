#!/usr/bin/env bash
# =============================================================================
#  test-dashboard-libs.sh — non-destructive tests for lib/dashboard helpers
#
#  Run as your normal user (no sudo, no network, no system changes):
#      bash tests/test-dashboard-libs.sh
#
#  All temporary state lives under one mktemp directory removed on exit.
# =============================================================================
set -euo pipefail

TEST_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/.." && pwd)"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/offensive-box-setup-dashboard-tests.XXXXXX")

cleanup() {
  rm -rf -- "$WORK"
  return 0
}
trap cleanup EXIT

# shellcheck source=../lib/dashboard/config.sh
source "$REPO_ROOT/lib/dashboard/config.sh"
# shellcheck source=../lib/dashboard/ui.sh
source "$REPO_ROOT/lib/dashboard/ui.sh"
# shellcheck source=../lib/dashboard/manifest.sh
source "$REPO_ROOT/lib/dashboard/manifest.sh"
# shellcheck source=../lib/dashboard/scan.sh
source "$REPO_ROOT/lib/dashboard/scan.sh"
# shellcheck source=../lib/dashboard/remote.sh
source "$REPO_ROOT/lib/dashboard/remote.sh"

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

# ---------------------------------------------------------------------------
section "manifest parsing"

fixture_ini="$WORK/manifest.ini"
cat > "$fixture_ini" <<'EOF'
# manifest comment
[media]
alpha
beta
[other]
gamma
delta
[pins]
FOO=bar
BAZ="qux"
[web]
nuclei
EOF

check_eq "manifest_block returns all manifest lines" \
  "$(manifest_block "$fixture_ini")" \
  "# manifest comment"$'\n'"[media]"$'\n'"alpha"$'\n'"beta"$'\n'"[other]"$'\n'"gamma"$'\n'"delta"$'\n'"[pins]"$'\n'"FOO=bar"$'\n'"BAZ=\"qux\""$'\n'"[web]"$'\n'"nuclei"
check_eq "manifest_section returns trimmed entries for one section" \
  "$(manifest_section "$fixture_ini" media | tr '\n' ' ')" "alpha beta "
check_eq "manifest_section returns a second section" \
  "$(manifest_section "$fixture_ini" other | tr '\n' ' ')" "gamma delta "
check_eq "manifest_section ignores unknown sections" \
  "$(manifest_section "$fixture_ini" absent | tr '\n' ' ')" ""
check_eq "manifest_block returns nothing for a missing file" \
  "$(manifest_block "$WORK/missing.ini")" ""
check_eq "get_manifest_pin reads key=value entries" \
  "$(get_manifest_pin "$fixture_ini" FOO)" "bar"
check_eq "get_manifest_pin preserves quoted values" \
  "$(get_manifest_pin "$fixture_ini" BAZ)" '"qux"'
check_eq "get_manifest_pin returns nothing for a missing key" \
  "$(get_manifest_pin "$fixture_ini" ABSENT)" ""

if manifest_section "$USER_APPS" media | grep -qx ffmpeg; then
  pass "dashboard manifest_section finds ffmpeg in fedora-user-apps [media]"
else
  fail "dashboard manifest_section finds ffmpeg in fedora-user-apps [media]"
fi
if manifest_section "$SECURITY_TOOLS" web | grep -qx nuclei; then
  pass "dashboard manifest_section finds nuclei in fedora-pentest [web]"
else
  fail "dashboard manifest_section finds nuclei in fedora-pentest [web]"
fi
if manifest_block "$VPS_MANIFEST" | awk -F'\t' '$1 == "subfinder" { found=1 } END { exit !found }'; then
  pass "dashboard manifest_block parses vps-hunting-server tool rows"
else
  fail "dashboard manifest_block parses vps-hunting-server tool rows"
fi

load_pins
seclists_ref="${FED_PINS[SECLISTS_REF]:-}"
if [[ ${#seclists_ref} -eq 40 && $seclists_ref == "${VPS_PINS[SECLISTS_REF]:-}" ]]; then
  pass "load_pins loads shared FED_PINS/VPS_PINS values"
else
  fail "load_pins loads shared FED_PINS/VPS_PINS values"
fi
if [[ -n ${VPS_PINS[GO_VERSION]:-} && -n ${FED_PINS[SECLISTS_URL]:-} ]]; then
  pass "load_pins loads Go and URL pins"
else
  fail "load_pins loads Go and URL pins"
fi
load_pentest_script_pins
if [[ ${#BURP_INSTALLER_SHA256} -eq 64 && ${#CAIDO_CLI_SHA256} -eq 64 && ${#CAIDO_DESKTOP_SHA256} -eq 64 && -n $BURP_VERSION && -n $CAIDO_VERSION ]]; then
  pass "load_pentest_script_pins reads Burp/Caido constants"
else
  fail "load_pentest_script_pins reads Burp/Caido constants"
fi

fixture_script="$WORK/script.sh"
cat > "$fixture_script" <<'EOF'
#!/usr/bin/env bash
DEMO_VERSION="1.2.3"
OTHER="value"
EOF
check_eq "script_constant reads a quoted constant" \
  "$(script_constant "$fixture_script" DEMO_VERSION)" "1.2.3"
check_eq "script_constant returns nothing for a missing constant" \
  "$(script_constant "$fixture_script" MISSING)" ""
ln -s "$fixture_script" "$WORK/script-link.sh"
check_eq "script_constant refuses symlinked scripts" \
  "$(script_constant "$WORK/script-link.sh" DEMO_VERSION)" ""

# ---------------------------------------------------------------------------
section "OS release and target context"

release_fedora="$WORK/os-fedora"
cat > "$release_fedora" <<'EOF'
ID=fedora
VERSION_ID="45"
PRETTY_NAME="Fedora Linux 45 (Workstation Edition)"
ID_LIKE="rhel centos"
EOF
release_debian="$WORK/os-debian"
cat > "$release_debian" <<'EOF'
ID=debian
VERSION_ID="13"
PRETTY_NAME="Debian GNU/Linux 13"
EOF
release_derivative="$WORK/os-mint"
cat > "$release_derivative" <<'EOF'
ID=linuxmint
VERSION_ID="22"
PRETTY_NAME="Linux Mint 22"
ID_LIKE="ubuntu debian"
EOF

check_eq "os_release_field reads quoted values" \
  "$(OS_RELEASE_FILE="$release_fedora" os_release_field VERSION_ID)" "45"
check_eq "os_release_field reads unquoted values" \
  "$(OS_RELEASE_FILE="$release_fedora" os_release_field ID)" "fedora"
check_eq "os_release_field returns nothing when the file is missing" \
  "$(OS_RELEASE_FILE="$WORK/missing-os" os_release_field ID)" ""

check_eq "dashboard_init_context detects Fedora" \
  "$(OS_RELEASE_FILE="$release_fedora" dashboard_init_context >/dev/null; printf '%s|%s' "$TARGET" "$TARGET_LABEL")" \
  "fedora|Fedora workstation"
check_eq "dashboard_init_context detects Debian" \
  "$(OS_RELEASE_FILE="$release_debian" dashboard_init_context >/dev/null; printf '%s|%s' "$TARGET" "$TARGET_LABEL")" \
  "vps|Debian/Ubuntu VPS"
if OS_RELEASE_FILE="$release_derivative" dashboard_init_context >/dev/null; then
  if [[ $TARGET == vps && $TARGET_LABEL == *"derivative: linuxmint"* ]]; then
    pass "dashboard_init_context detects Debian-family derivatives"
  else
    fail "dashboard_init_context detects Debian-family derivatives (got: $TARGET / $TARGET_LABEL)"
  fi
else
  fail "dashboard_init_context detects Debian-family derivatives"
fi

# ---------------------------------------------------------------------------
section "stamp helpers"

bin_dir="$WORK/bin"
mkdir -p "$bin_dir"
tool_bin="$bin_dir/demo-tool"
printf '#!/bin/sh\nexit 0\n' > "$tool_bin"
chmod 0755 "$tool_bin"
tool_sha=$(sha256sum "$tool_bin" | awk '{print $1}')

fed_stamp="$WORK/fedora.stamp"
printf 'demo|1.0.0\nsha256=%s\n' "$tool_sha" > "$fed_stamp"
vps_stamp="$WORK/vps.stamp"
printf 'demo|1.0.0\nsha256 %s\n' "$tool_sha" > "$vps_stamp"

if stamp_key_matches "$fed_stamp" "demo|1.0.0"; then
  pass "stamp_key_matches accepts a matching key"
else
  fail "stamp_key_matches accepts a matching key"
fi
if stamp_key_matches "$fed_stamp" "demo|2.0.0"; then
  fail "stamp_key_matches rejects a mismatched key"
else
  pass "stamp_key_matches rejects a mismatched key"
fi
ln -s "$fed_stamp" "$WORK/fedora-link.stamp"
if stamp_key_matches "$WORK/fedora-link.stamp" "demo|1.0.0"; then
  fail "stamp_key_matches rejects symlinked stamps"
else
  pass "stamp_key_matches rejects symlinked stamps"
fi

if fedora_stamp_matches "$fed_stamp" "demo|1.0.0" "$tool_bin"; then
  pass "fedora_stamp_matches accepts key and http sha256 format"
else
  fail "fedora_stamp_matches accepts key and executable hash"
fi
if fedora_stamp_matches "$vps_stamp" "demo|1.0.0" "$tool_bin"; then
  fail "fedora_stamp_matches rejects the VPS sha256 format"
else
  pass "fedora_stamp_matches rejects the VPS sha256 format"
fi
if fedora_stamp_matches "$fed_stamp" "demo|1.0.0"; then
  pass "fedora_stamp_matches accepts key-only checks"
else
  fail "fedora_stamp_matches accepts key-only checks"
fi
non_exec="$bin_dir/non-exec"
printf '#!/bin/sh\n' > "$non_exec"
chmod 0644 "$non_exec"
if fedora_stamp_matches "$fed_stamp" "demo|1.0.0" "$non_exec"; then
  fail "fedora_stamp_matches rejects non-executable files"
else
  pass "fedora_stamp_matches rejects non-executable files"
fi

if vps_stamp_matches "$vps_stamp" "demo|1.0.0" "$tool_bin"; then
  pass "vps_stamp_matches accepts key and VPS sha256 format"
else
  fail "vps_stamp_matches accepts key and VPS sha256 format"
fi
if vps_stamp_matches "$fed_stamp" "demo|1.0.0" "$tool_bin"; then
  fail "vps_stamp_matches rejects the Fedora sha256 format"
else
  pass "vps_stamp_matches rejects the Fedora sha256 format"
fi
if vps_stamp_matches "$vps_stamp" "demo|1.0.0"; then
  pass "vps_stamp_matches accepts key-only checks"
else
  fail "vps_stamp_matches accepts key-only checks"
fi
wrong_hash="$WORK/wrong-hash.stamp"
printf 'demo|1.0.0\nsha256 %064d\n' 0 > "$wrong_hash"
if vps_stamp_matches "$wrong_hash" "demo|1.0.0" "$tool_bin"; then
  fail "vps_stamp_matches rejects an artifact hash mismatch"
else
  pass "vps_stamp_matches rejects an artifact hash mismatch"
fi

# ---------------------------------------------------------------------------
section "VPS expected stamp keys"

arjun_lock="$VPS_LOCK_DIR/python/arjun.txt"
arjun_ver="$(awk '/^[A-Za-z0-9][A-Za-z0-9._-]*==/{split($1, a, "=="); print a[2]; exit}' "$arjun_lock")"
arjun_sha="$(sha256sum "$arjun_lock" | awk '{print $1}')"
check_eq "vps_expected_stamp_key builds a pipx key with lock hash" \
  "$(vps_expected_stamp_key arjun pipx "$arjun_ver" arjun - - -)" \
  "pipx|arjun==${arjun_ver}|lock:${arjun_sha}"

check_eq "vps_expected_stamp_key marks the nuclei Go wrapper" \
  "$(vps_expected_stamp_key nuclei go v3.11.1 github.com/projectdiscovery/nuclei - - -)" \
  "go|github.com/projectdiscovery/nuclei@v3.11.1|wrapper:1"
check_eq "vps_expected_stamp_key leaves other Go tools unmarked" \
  "$(vps_expected_stamp_key subfinder go v2.17.0 github.com/projectdiscovery/subfinder/v2/cmd/subfinder - - -)" \
  "go|github.com/projectdiscovery/subfinder/v2/cmd/subfinder@v2.17.0"

gem_lock="$VPS_LOCK_DIR/ruby/wpscan.txt"
gem_name="$(awk '!/^#/ && NF {print $1; exit}' "$gem_lock")"
gem_ver="$(awk '!/^#/ && NF {print $2; exit}' "$gem_lock")"
gem_sha="$(sha256sum "$gem_lock" | awk '{print $1}')"
check_eq "vps_expected_stamp_key builds a gem key with lock hash" \
  "$(vps_expected_stamp_key wpscan gem "$gem_ver" "$gem_name" - - -)" \
  "gem|${gem_name}@${gem_ver}|lock:${gem_sha}"

if vps_expected_stamp_key missing-tool pipx 1.0.0 missing - - - >/dev/null 2>&1; then
  fail "vps_expected_stamp_key fails when the lock file is missing"
else
  pass "vps_expected_stamp_key fails when the lock file is missing"
fi

# ---------------------------------------------------------------------------
section "dashboard UI helpers"

check_eq "ui_truncate keeps short text" \
  "$(ui_truncate "short" 10)" "short"
truncated="$(ui_truncate "abcdefghijklmnopqrstuvwxyz" 12)"
if [[ ${#truncated} -le 12 && $truncated == *"$UI_ELLIPSIS" ]]; then
  pass "ui_truncate shortens long text to the requested width"
else
  fail "ui_truncate shortens long text to the requested width (got: ${truncated@Q})"
fi

ui_menu_select "Test menu" "alpha" "beta" "gamma" <<< "2" >/dev/null
check_eq "ui_menu_select non-TTY numeric selection" "$MENU_SELECTION" "1"
ui_menu_select "Test menu" "alpha" "beta" <<< $'99\n2' >/dev/null
check_eq "ui_menu_select reprompts after an invalid selection" "$MENU_SELECTION" "1"
if ui_menu_select "Test menu" "alpha" "beta" <<< "q" >/dev/null; then
  fail "ui_menu_select q returns to caller"
else
  pass "ui_menu_select q returns to caller"
fi
check_eq "ui_menu_select clears selection on back" "$MENU_SELECTION" "-1"
if ui_menu_select "Test menu" "alpha" < /dev/null >/dev/null; then
  fail "ui_menu_select EOF returns to caller"
else
  pass "ui_menu_select EOF returns to caller"
fi

if confirm_action "Proceed?" <<< "y" >/dev/null; then
  pass "confirm_action accepts yes"
else
  fail "confirm_action accepts yes"
fi
if confirm_action "Proceed?" <<< "n" >/dev/null; then
  fail "confirm_action rejects no"
else
  pass "confirm_action rejects no"
fi

menu_out=$(ui_menu_select "Test menu" "alpha|first action" "beta|second action" <<< "2")
if [[ $menu_out == *" 2) beta  -  second action"* ]]; then
  pass "ui_menu_select formats label|description items in line mode"
else
  fail "ui_menu_select formats label|description items in line mode"
fi

many_items=()
for i in $(seq 1 12); do
  many_items+=("item $i")
done
ui_menu_select "Many items" "${many_items[@]}" <<< "12" >/dev/null
check_eq "ui_menu_select accepts multi-digit selection in line mode" "$MENU_SELECTION" "11"

health_out=$(ui_health "$UI_MARK_OK" "" "Parity" "PASS")
if [[ $health_out == *"Parity"* && $health_out == *"PASS"* ]]; then
  pass "ui_health renders mark, label, and detail"
else
  fail "ui_health renders mark, label, and detail"
fi
notice_out=$(ui_notice "Cancelled." "")
if [[ $notice_out == *"Cancelled."* ]]; then
  pass "ui_notice renders a status notice"
else
  fail "ui_notice renders a status notice"
fi
prompt_out=$(ui_prompt "Name" "default" <<< "" 2>/dev/null)
check_eq "ui_prompt uses the default for an empty reply" "$prompt_out" "default"
prompt_out=$(ui_prompt "Name" "" <<< "  value  " 2>/dev/null)
check_eq "ui_prompt trims non-secret replies" "$prompt_out" "value"

set +e
interactive_fail_out=$(run_cmd_interactive bash -c 'printf child-failed; exit 7' 2>&1)
interactive_fail_rc=$?
interactive_ok_out=$(run_cmd_interactive bash -c 'printf child-ok; exit 0' 2>&1)
interactive_ok_rc=$?
set -e
check_eq "run_cmd_interactive propagates a failure exit status" "$interactive_fail_rc" "7"
check_eq "run_cmd_interactive returns 0 for success" "$interactive_ok_rc" "0"
if [[ $interactive_fail_out == *"Failed with exit code 7"* \
  && $interactive_fail_out != *"Finished successfully"* ]]; then
  pass "run_cmd_interactive reports failure without success wording"
else
  fail "run_cmd_interactive reports failure without success wording (got: $interactive_fail_out)"
fi
if [[ $interactive_ok_out == *"Finished successfully"* ]]; then
  pass "run_cmd_interactive reports success"
else
  fail "run_cmd_interactive reports success (got: $interactive_ok_out)"
fi

extract_dashboard_function() {
  local fn=$1
  awk -v fn="$fn" '
    $0 ~ "^" fn "\\(\\) \\{" { in_fn=1 }
    in_fn { print }
    in_fn && /^}/ { exit }
  ' "$REPO_ROOT/dashboard.sh"
}

printf '#!/usr/bin/env bash\nexit 7\n' > "$WORK/fail-verify.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/ok-verify.sh"

preview_failure_result=$(
  set -e
  eval "$(extract_dashboard_function finish_action_failure)"
  eval "$(extract_dashboard_function run_dashboard_action)"
  eval "$(extract_dashboard_function action_remote_vps_update_preview)"
  DASHBOARD_NOTICE=""
  pause_count=0
  ui_begin_action() { :; }
  ui_note() { :; }
  pause_return() { pause_count=$((pause_count + 1)); }
  remote_vps_build_update_preview_script() { printf 'preview'; }
  remote_vps_exec_stream() { return 42; }
  action_remote_vps_update_preview
  printf 'pause=%s\nnotice=%s\n' "$pause_count" "$DASHBOARD_NOTICE"
) || preview_failure_result="SUBSHELL_FAILED"
if [[ $preview_failure_result == *"pause=1"* \
  && $preview_failure_result == *"Action failed (exit code 42)"* ]]; then
  pass "remote preview caller surfaces failure and pauses"
else
  fail "remote preview caller surfaces failure and pauses (got: $preview_failure_result)"
fi

verify_failure_result=$(
  set -e
  eval "$(extract_dashboard_function finish_action_failure)"
  eval "$(extract_dashboard_function run_dashboard_action)"
  eval "$(extract_dashboard_function action_remote_vps_verify)"
  DASHBOARD_NOTICE=""
  REMOTE_VPS_USER=root
  REMOTE_VPS_HOST=vps.example.test
  REMOTE_VPS_NEED_SCAN=0
  pause_count=0
  ui_begin_action() { :; }
  ui_note() { :; }
  pause_return() { pause_count=$((pause_count + 1)); }
  remote_vps_build_verify_script() { printf 'verify'; }
  remote_vps_exec_stream() { return 23; }
  action_remote_vps_verify
  printf 'scan=%s\npause=%s\nnotice=%s\n' \
    "$REMOTE_VPS_NEED_SCAN" "$pause_count" "$DASHBOARD_NOTICE"
) || verify_failure_result="SUBSHELL_FAILED"
if [[ $verify_failure_result == *"scan=0"* \
  && $verify_failure_result == *"pause=1"* \
  && $verify_failure_result == *"Action failed (exit code 23)"* ]]; then
  pass "remote verify caller surfaces failure without requesting success scan"
else
  fail "remote verify caller surfaces failure without requesting success scan (got: $verify_failure_result)"
fi

verify_success_result=$(
  set -e
  eval "$(extract_dashboard_function finish_action_failure)"
  eval "$(extract_dashboard_function run_dashboard_action)"
  eval "$(extract_dashboard_function action_remote_vps_verify)"
  DASHBOARD_NOTICE=""
  REMOTE_VPS_USER=root
  REMOTE_VPS_HOST=vps.example.test
  REMOTE_VPS_NEED_SCAN=0
  pause_count=0
  ui_begin_action() { :; }
  ui_note() { :; }
  pause_return() { pause_count=$((pause_count + 1)); }
  remote_vps_build_verify_script() { printf 'verify'; }
  remote_vps_exec_stream() { return 0; }
  action_remote_vps_verify
  printf 'scan=%s\npause=%s\nnotice=%s\n' \
    "$REMOTE_VPS_NEED_SCAN" "$pause_count" "$DASHBOARD_NOTICE"
) || verify_success_result="SUBSHELL_FAILED"
if [[ $verify_success_result == *"scan=1"* \
  && $verify_success_result == *"pause=1"* \
  && $verify_success_result == *$'\nnotice=' ]]; then
  pass "remote verify caller requests rescan after success"
else
  fail "remote verify caller requests rescan after success (got: $verify_success_result)"
fi

apply_failure_result=$(
  set -e
  eval "$(extract_dashboard_function finish_action_failure)"
  eval "$(extract_dashboard_function run_dashboard_action)"
  eval "$(extract_dashboard_function action_remote_vps_update_apply)"
  DASHBOARD_NOTICE=""
  REMOTE_VPS_USER=root
  REMOTE_VPS_HOST=vps.example.test
  REMOTE_VPS_PORT=22
  REMOTE_VPS_NEED_SCAN=0
  pause_count=0
  ui_begin_action() { :; }
  ui_note() { :; }
  confirm_action() { return 0; }
  pause_return() { pause_count=$((pause_count + 1)); }
  remote_vps_build_update_script() { printf 'update'; }
  remote_vps_exec_stream() { return 17; }
  action_remote_vps_update_apply
  printf 'scan=%s\npause=%s\nnotice=%s\n' \
    "$REMOTE_VPS_NEED_SCAN" "$pause_count" "$DASHBOARD_NOTICE"
) || apply_failure_result="SUBSHELL_FAILED"
if [[ $apply_failure_result == *"scan=0"* \
  && $apply_failure_result == *"pause=1"* \
  && $apply_failure_result == *"Action failed (exit code 17)"* ]]; then
  pass "remote update apply caller surfaces failure without marking success"
else
  fail "remote update apply caller surfaces failure without marking success (got: $apply_failure_result)"
fi

local_apply_failure_result=$(
  set -e
  eval "$(extract_dashboard_function finish_action_failure)"
  eval "$(extract_dashboard_function run_dashboard_action)"
  eval "$(extract_dashboard_function action_verify_fedora)"
  DASHBOARD_NOTICE=""
  FEDORA_VERIFY_SCRIPT="$WORK/fail-verify.sh"
  NEED_RESCAN=0
  pause_count=0
  require_script() { return 0; }
  ui_begin_action() { :; }
  pause_return() { pause_count=$((pause_count + 1)); }
  action_verify_fedora
  printf 'rescan=%s\npause=%s\nnotice=%s\n' \
    "$NEED_RESCAN" "$pause_count" "$DASHBOARD_NOTICE"
) || local_apply_failure_result="SUBSHELL_FAILED"
if [[ $local_apply_failure_result == *"rescan=0"* \
  && $local_apply_failure_result == *"pause=1"* \
  && $local_apply_failure_result == *"Action failed (exit code 7)"* ]]; then
  pass "local verify caller surfaces failure without aborting or rescanning"
else
  fail "local verify caller surfaces failure without aborting or rescanning (got: $local_apply_failure_result)"
fi

local_apply_success_result=$(
  set -e
  eval "$(extract_dashboard_function finish_action_failure)"
  eval "$(extract_dashboard_function run_dashboard_action)"
  eval "$(extract_dashboard_function action_verify_fedora)"
  DASHBOARD_NOTICE=""
  FEDORA_VERIFY_SCRIPT="$WORK/ok-verify.sh"
  NEED_RESCAN=0
  pause_count=0
  require_script() { return 0; }
  ui_begin_action() { :; }
  pause_return() { pause_count=$((pause_count + 1)); }
  action_verify_fedora
  printf 'rescan=%s\npause=%s\nnotice=%s\n' \
    "$NEED_RESCAN" "$pause_count" "$DASHBOARD_NOTICE"
) || local_apply_success_result="SUBSHELL_FAILED"
if [[ $local_apply_success_result == *"rescan=1"* \
  && $local_apply_success_result == *"pause=1"* \
  && $local_apply_success_result == *$'\nnotice=' ]]; then
  pass "local verify caller rescans after success"
else
  fail "local verify caller rescans after success (got: $local_apply_success_result)"
fi

# ---------------------------------------------------------------------------
section "compact header and router removal"

compact_out=$(ui_compact_header "Offensive Box Setup Dashboard" "$UI_MARK_OK" "" \
  "Fedora 45 · alice · x86_64 · read-only scan")
if [[ $compact_out == *"Offensive Box Setup Dashboard"* \
  && $compact_out == *"Fedora 45"* \
  && $compact_out == *"read-only scan"* ]]; then
  pass "ui_compact_header renders title, mark, and context on one line"
else
  fail "ui_compact_header renders title, mark, and context on one line"
fi
if ! grep -qi router "$REPO_ROOT/dashboard.sh" "$REPO_ROOT/lib/dashboard/scan.sh" \
  "$REPO_ROOT/lib/dashboard/config.sh"; then
  pass "router helper is removed from dashboard code"
else
  fail "router helper is removed from dashboard code"
fi

# ---------------------------------------------------------------------------
section "remote VPS helpers"

check_eq "remote_vps_valid_host accepts hostnames" \
  "$(remote_vps_valid_host vps.example.test && echo yes || echo no)" "yes"
check_eq "remote_vps_valid_host accepts IPv4 addresses" \
  "$(remote_vps_valid_host 203.0.113.10 && echo yes || echo no)" "yes"
check_eq "remote_vps_valid_host accepts bracketed IPv6 addresses" \
  "$(remote_vps_valid_host '[2001:db8::1]' && echo yes || echo no)" "yes"
check_eq "remote_vps_valid_host rejects option injection" \
  "$(remote_vps_valid_host -oProxyCommand=id && echo yes || echo no)" "no"
check_eq "remote_vps_valid_host rejects whitespace" \
  "$(remote_vps_valid_host 'bad host' && echo yes || echo no)" "no"
check_eq "remote_vps_valid_port accepts custom ports" \
  "$(remote_vps_valid_port 2222 && echo yes || echo no)" "yes"
check_eq "remote_vps_valid_port rejects port 0" \
  "$(remote_vps_valid_port 0 && echo yes || echo no)" "no"
check_eq "remote_vps_valid_port rejects ports above 65535" \
  "$(remote_vps_valid_port 65536 && echo yes || echo no)" "no"
check_eq "remote_vps_valid_user accepts sudo users" \
  "$(remote_vps_valid_user ubuntu && echo yes || echo no)" "yes"
check_eq "remote_vps_valid_user rejects shell metacharacters" \
  "$(remote_vps_valid_user 'root;id' && echo yes || echo no)" "no"

REMOTE_VPS_HOST=vps.example.test
REMOTE_VPS_PORT=2222
REMOTE_VPS_USER=root
REMOTE_VPS_KEY=/tmp/id_ed25519
REMOTE_VPS_PASSWORD=""
REMOTE_VPS_SSH_ARGS=()
remote_vps_build_ssh_args
ssh_args="${REMOTE_VPS_SSH_ARGS[*]}"
if [[ $ssh_args == *"-p 2222"* && $ssh_args == *"StrictHostKeyChecking=accept-new"* \
  && $ssh_args == *"-i /tmp/id_ed25519"* && $ssh_args == *"IdentitiesOnly=yes"* ]]; then
  pass "remote_vps_build_ssh_args builds key-based SSH options"
else
  fail "remote_vps_build_ssh_args builds key-based SSH options (got: $ssh_args)"
fi

REMOTE_VPS_KEY=""
REMOTE_VPS_PASSWORD=secret
REMOTE_VPS_SSH_ARGS=()
remote_vps_build_ssh_args
ssh_args="${REMOTE_VPS_SSH_ARGS[*]}"
if [[ $ssh_args == *"PubkeyAuthentication=no"* \
  && $ssh_args == *"PreferredAuthentications=password,keyboard-interactive"* ]]; then
  pass "remote_vps_build_ssh_args builds password-based SSH options"
else
  fail "remote_vps_build_ssh_args builds password-based SSH options (got: $ssh_args)"
fi

REMOTE_VPS_USER=root
check_eq "remote_vps_wrap_command runs as root directly" \
  "$(remote_vps_wrap_command QUJD)" \
  "printf %s QUJD | base64 -d | bash"
REMOTE_VPS_USER=ubuntu
REMOTE_VPS_SUDO_PASSWORD=""
check_eq "remote_vps_wrap_command uses sudo -n for non-root" \
  "$(remote_vps_wrap_command QUJD)" \
  "sudo -n bash -c 'printf %s QUJD | base64 -d | bash'"
REMOTE_VPS_SUDO_PASSWORD=sudosecret
check_eq "remote_vps_wrap_command uses sudo -S with a password" \
  "$(remote_vps_wrap_command QUJD)" \
  "sudo -S -p '' bash -c 'printf %s QUJD | base64 -d | bash'"

remote_vps_clear_credentials
if prompt_remote_vps_credentials <<< $'vps.example.test\n2222\nroot\n\nsecretpass' >/dev/null 2>&1; then
  if [[ $REMOTE_VPS_HOST == vps.example.test && $REMOTE_VPS_PORT == 2222 \
    && $REMOTE_VPS_USER == root && $REMOTE_VPS_KEY == "" \
    && $REMOTE_VPS_PASSWORD == secretpass && $REMOTE_VPS_SUDO_PASSWORD == "" ]]; then
    pass "prompt_remote_vps_credentials captures root password credentials"
  else
    fail "prompt_remote_vps_credentials captures root password credentials"
  fi
else
  fail "prompt_remote_vps_credentials captures root password credentials"
fi
remote_vps_clear_credentials
key_fixture="$WORK/test-id_ed25519"
printf 'test key fixture\n' > "$key_fixture"
chmod 600 "$key_fixture"
if prompt_remote_vps_credentials <<< $'vps.example.test\n2222\nubuntu\n'"$key_fixture"$'\n' >/dev/null 2>&1; then
  if [[ $REMOTE_VPS_USER == ubuntu && $REMOTE_VPS_KEY == "$key_fixture" \
    && $REMOTE_VPS_PASSWORD == "" && $REMOTE_VPS_SUDO_PASSWORD == "" ]]; then
    pass "prompt_remote_vps_credentials captures key-based credentials"
  else
    fail "prompt_remote_vps_credentials captures key-based credentials"
  fi
else
  fail "prompt_remote_vps_credentials captures key-based credentials"
fi
remote_vps_clear_credentials
askpass_out=$(REMOTE_VPS_PASSWORD='askpass secret' remote_vps_run_with_askpass \
  bash -c '"$SSH_ASKPASS" prompt; find "$(dirname "$SSH_ASKPASS")" -maxdepth 1 -type f -printf "%f\n"' 2>/dev/null)
if [[ $askpass_out == *"askpass secret"* && $askpass_out == *"askpass.sh"* \
  && $askpass_out != *"password"* ]]; then
  pass "remote_vps_run_with_askpass serves the password without storing it in a file"
else
  fail "remote_vps_run_with_askpass serves the password without storing it in a file"
fi
remote_vps_clear_credentials
if prompt_remote_vps_credentials <<< $'vps.example.test\n22\nubuntu\n\nsshpass\nsudopass' >/dev/null 2>&1; then
  if [[ $REMOTE_VPS_USER == ubuntu && $REMOTE_VPS_PASSWORD == sshpass \
    && $REMOTE_VPS_SUDO_PASSWORD == sudopass ]]; then
    pass "prompt_remote_vps_credentials captures non-root sudo credentials"
  else
    fail "prompt_remote_vps_credentials captures non-root sudo credentials"
  fi
else
  fail "prompt_remote_vps_credentials captures non-root sudo credentials"
fi
remote_vps_clear_credentials
if [[ -z $REMOTE_VPS_PASSWORD && -z $REMOTE_VPS_SUDO_PASSWORD && -z $REMOTE_VPS_HOST ]]; then
  pass "remote_vps_clear_credentials clears connection secrets"
else
  fail "remote_vps_clear_credentials clears connection secrets"
fi

scan_script=$(remote_vps_build_scan_script)
if printf '%s\n' "$scan_script" | bash -n; then
  pass "remote scan script has valid shell syntax"
else
  fail "remote scan script has valid shell syntax"
fi
if [[ $scan_script == *"APT_PACKAGES=("* && $scan_script == *"subfinder"* \
  && $scan_script == *"TOOL_KEYS=("* && $scan_script == *"VERIFY_SUMMARY"* ]]; then
  pass "remote scan script embeds packages, tool keys, and verify parsing"
else
  fail "remote scan script embeds packages, tool keys, and verify parsing"
fi

verify_script=$(remote_vps_build_verify_script)
if printf '%s\n' "$verify_script" | bash -n; then
  pass "remote verify script has valid shell syntax"
else
  fail "remote verify script has valid shell syntax"
fi
if [[ $verify_script == *"/var/lib/vps-hunting/installer/install-vps.sh"* \
  && $verify_script == *"--verify"* && $verify_script == *"runuser -u hunter"* ]]; then
  pass "remote verify script runs the snapshot as hunter"
else
  fail "remote verify script runs the snapshot as hunter"
fi

verify_note_block=$(sed -n '/^action_remote_vps_verify()/,/^}/p' "$REPO_ROOT/dashboard.sh")
if [[ $verify_note_block == *"No system configuration is changed"* \
  && $verify_note_block == *"verification report/log is saved"* \
  && $verify_note_block != *"No files are changed"* ]] \
  && grep -q 'Verify VPS toolset|Check the saved VPS installer and save a verification report/log' \
    "$REPO_ROOT/dashboard.sh"; then
  pass "remote verify note/menu distinguishes saved report from system config"
else
  fail "remote verify note/menu distinguishes saved report from system config"
fi

update_script=$(remote_vps_build_update_script)
preview_script=$(remote_vps_build_update_preview_script)
if printf '%s\n' "$update_script" | bash -n && printf '%s\n' "$preview_script" | bash -n; then
  pass "remote update and preview scripts have valid shell syntax"
else
  fail "remote update and preview scripts have valid shell syntax"
fi
if [[ $update_script == *"apt-get update"* && $update_script == *"apt-get -y upgrade"* \
  && $preview_script != *"[dry-run]"* ]] \
  && [[ $preview_script == *"apt-get -s upgrade"* ]]; then
  pass "remote update/preview scripts use the expected apt commands"
else
  fail "remote update/preview scripts use the expected apt commands"
fi

apt_stub_dir="$WORK/apt-stub"
mkdir -p "$apt_stub_dir"
cat > "$apt_stub_dir/apt-get" <<'EOF'
#!/usr/bin/env bash
if [[ " $* " == *" -s "* || " $* " == *" --simulate "* ]]; then
  printf 'APT_SIM %s\n' "$*" >> "$APT_STUB_LOG"
  case ${APT_SIM_MODE:-upgrades} in
    fail)
      printf 'E: simulated apt simulation failure\n' >&2
      exit 100
      ;;
    empty)
      printf 'Reading package lists...\nBuilding dependency tree...\n0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.\n'
      ;;
    *)
      cat <<'OUT'
NOTE: This is only a simulation!
Reading package lists...
Building dependency tree...
Inst openssl [3.0.13-0ubuntu3.2] (3.0.13-0ubuntu3.4 Ubuntu:24.04/noble-updates [amd64])
Inst curl [8.5.0-2ubuntu10.5] (8.5.0-2ubuntu10.6 Ubuntu:24.04/noble-updates [amd64])
Conf openssl (3.0.13-0ubuntu3.4 Ubuntu:24.04/noble-updates [amd64])
Summary:
  Upgrading: 2, Installing: 0, Removing: 0, Not Upgrading: 0
OUT
      ;;
  esac
  exit 0
fi
printf 'APT %s\n' "$*" >> "$APT_STUB_LOG"
EOF
chmod 0755 "$apt_stub_dir/apt-get"

check_remote_os_compat() {
  local label=$1 id=$2 id_like=$3 want_compat=$4
  local release="$WORK/os-${label}.release"
  local preview_file="$WORK/preview-${label}.sh"
  local update_file="$WORK/update-${label}.sh"
  local preview_log="$WORK/apt-preview-${label}.log"
  local update_log="$WORK/apt-update-${label}.log"
  local preview_out update_out preview_rc=0 update_rc=0

  printf 'ID=%s\nID_LIKE="%s"\nPRETTY_NAME="%s"\n' \
    "$id" "$id_like" "$label" > "$release"
  REMOTE_VPS_OS_ID=$id
  REMOTE_VPS_OS_ID_LIKE=$id_like
  REMOTE_VPS_OS_PRETTY=$label
  remote_vps_set_compat
  if (( want_compat )); then
    check_eq "$label: compatibility detects Debian/Ubuntu derivative" \
      "$REMOTE_VPS_COMPAT_OK/$REMOTE_VPS_COMPAT_TEXT" "1/Debian/Ubuntu"
  else
    check_eq "$label: compatibility rejects unsupported OS" \
      "$REMOTE_VPS_COMPAT_OK/$REMOTE_VPS_COMPAT_TEXT" "0/$label · actions unavailable"
  fi

  sed "s|/etc/os-release|$release|g" <<<"$preview_script" > "$preview_file"
  sed "s|/etc/os-release|$release|g" <<<"$update_script" > "$update_file"
  : > "$preview_log"
  : > "$update_log"
  preview_out=$(APT_STUB_LOG="$preview_log" PATH="$apt_stub_dir:$PATH" \
    bash "$preview_file" 2>&1) || preview_rc=$?
  update_out=$(APT_STUB_LOG="$update_log" PATH="$apt_stub_dir:$PATH" \
    bash "$update_file" 2>&1) || update_rc=$?

  if (( want_compat )); then
    if (( preview_rc == 0 && update_rc == 0 )) \
      && [[ $preview_out == *"openssl"* \
        && $preview_out == *"3.0.13-0ubuntu3.4"* \
        && $preview_out == *"curl"* \
        && $preview_out == *"no changes were made"* \
        && $preview_out != *"[dry-run] apt-get"* \
        && $preview_out != *"Conf openssl"* \
        && $update_out == *"VPS updates finished."* ]] \
      && grep -qx 'APT_SIM -s upgrade' "$preview_log" \
      && ! grep -q '^APT ' "$preview_log" \
      && ! grep -q '^APT_SIM ' "$update_log" \
      && grep -qx 'APT update' "$update_log" \
      && grep -q '^APT -y upgrade ' "$update_log"; then
      pass "$label: preview lists simulated upgrades read-only and update accepts derivative"
    else
      fail "$label: preview lists simulated upgrades read-only and update accepts derivative (preview rc=$preview_rc update rc=$update_rc preview=$preview_out preview_log=$(cat "$preview_log") update=$update_out update_log=$(cat "$update_log"))"
    fi
  else
    if (( preview_rc != 0 && update_rc != 0 )) \
      && [[ $preview_out == *"which is not supported here"* \
        && $update_out == *"which is not supported here"* ]] \
      && [[ ! -s $preview_log && ! -s $update_log ]]; then
      pass "$label: preview/update reject the same unsupported OS as compatibility"
    else
      fail "$label: preview/update reject the same unsupported OS as compatibility (preview rc=$preview_rc update rc=$update_rc preview=$preview_out update=$update_out)"
    fi
  fi
}

check_remote_os_compat debian debian "" 1
check_remote_os_compat ubuntu ubuntu "" 1
check_remote_os_compat mint linuxmint "ubuntu debian" 1
check_remote_os_compat pop pop "ubuntu debian" 1
check_remote_os_compat kali kali "debian" 1
check_remote_os_compat fedora fedora "rhel centos" 0
check_remote_os_compat arch arch "" 0

debian_preview="$WORK/preview-debian.sh"
sim_log="$WORK/apt-sim-status.log"
empty_out=$(APT_STUB_LOG="$sim_log" APT_SIM_MODE=empty PATH="$apt_stub_dir:$PATH" \
  bash "$debian_preview" 2>&1)
if [[ $empty_out == *"No package upgrades are pending"* \
  && $empty_out == *"no changes were made"* ]]; then
  pass "remote update preview reports when no upgrades are pending"
else
  fail "remote update preview reports when no upgrades are pending (got: $empty_out)"
fi

fail_log="$WORK/apt-sim-fail.log"
set +e
fail_out=$(APT_STUB_LOG="$fail_log" APT_SIM_MODE=fail PATH="$apt_stub_dir:$PATH" \
  bash "$debian_preview" 2>&1)
fail_rc=$?
set -e
if (( fail_rc == 100 )) \
  && [[ $fail_out == *"could not check available upgrades"* \
    && $fail_out == *"simulated apt simulation failure"* \
    && $fail_out != *"Preview complete"* ]] \
  && ! grep -q '^APT ' "$fail_log"; then
  pass "remote update preview fails closed when apt simulation fails"
else
  fail "remote update preview fails closed when apt simulation fails (rc=$fail_rc out=$fail_out log=$(cat "$fail_log"))"
fi

REMOTE_VPS_HOST=vps.example.test
REMOTE_VPS_PORT=22
REMOTE_VPS_USER=root
REMOTE_VPS_PASSWORD=""
REMOTE_VPS_SUDO_PASSWORD=""
remote_vps_exec_capture() {
  printf '%s\n' \
    $'OS_ID\tdebian' \
    $'OS_ID_LIKE\t' \
    $'OS_PRETTY\tDebian GNU/Linux 13' \
    $'APT\tffuf\tinstalled' \
    $'APT\tmassdns\tmissing' \
    $'TOOL\tsubfinder\tverified' \
    $'TOOL\tffuf\tunstamped' \
    $'TOOL\tnuclei\tmissing' \
    $'DATA\tSecLists\tready' \
    $'DATA\tAssetnote wordlists\tmissing' \
    $'RUNTIME_USER\tpresent' \
    $'RUNTIME_PREFIX\tpresent' \
    $'VERIFY_FILE\t/var/log/vps-hunting/verify/20261223-203000.log' \
    $'VERIFY_SUMMARY\tPASS=120 FAIL=0 WARN=2'
}
if refresh_remote_vps_scan; then
  pass "refresh_remote_vps_scan parses the remote protocol"
else
  fail "refresh_remote_vps_scan parses the remote protocol"
fi
check_eq "remote APT counts" "$REMOTE_VPS_APT_INSTALLED/$REMOTE_VPS_APT_TOTAL" "1/2"
check_eq "remote APT missing list" "${REMOTE_VPS_APT_MISSING[*]}" "massdns"
check_eq "remote tool counts" \
  "$REMOTE_VPS_TOOL_STAMPED/$REMOTE_VPS_TOOL_TOTAL/$REMOTE_VPS_TOOL_PRESENT" "1/3/2"
check_eq "remote data counts" "$REMOTE_VPS_DATA_READY/$REMOTE_VPS_DATA_TOTAL" "1/2"
check_eq "remote verification status" \
  "$REMOTE_VPS_VERIFY_STATUS/$REMOTE_VPS_VERIFY_PASS/$REMOTE_VPS_VERIFY_FAIL/$REMOTE_VPS_VERIFY_WARN" \
  "PASS/120/0/2"
check_eq "remote compatibility detection" "$REMOTE_VPS_COMPAT_OK" "1"
remote_out=$(COLUMNS=92 print_remote_vps_scan)
if [[ $remote_out == *"Offensive Box Setup Dashboard"* \
  && $remote_out == *"Debian/Ubuntu · root@vps.example.test · read-only scan"* \
  && $remote_out == *"120 passed · 0 failed · 2 warnings"* \
  && $remote_out != *"Host:"* && $remote_out != *"Router"* ]]; then
  pass "print_remote_vps_scan renders the compact remote overview"
else
  fail "print_remote_vps_scan renders the compact remote overview"
fi

# ---------------------------------------------------------------------------
section "repository path constants"

check_eq "CHECK_PARITY_SCRIPT path" "$CHECK_PARITY_SCRIPT" "$REPO_ROOT/scripts/check-parity.sh"
check_eq "CHECK_UPDATES_SCRIPT path" "$CHECK_UPDATES_SCRIPT" "$REPO_ROOT/scripts/check-updates.sh"
check_eq "INSTALL_FEDORA_SCRIPT path" "$INSTALL_FEDORA_SCRIPT" "$REPO_ROOT/scripts/install-fedora.sh"
check_eq "INSTALL_HYPRLAND_SCRIPT path" "$INSTALL_HYPRLAND_SCRIPT" "$REPO_ROOT/scripts/install-hyprland.sh"
check_eq "INSTALL_VPS_SCRIPT path" "$INSTALL_VPS_SCRIPT" "$REPO_ROOT/scripts/install-vps.sh"
check_eq "HARDEN_SSH_SCRIPT path" "$HARDEN_SSH_SCRIPT" "$REPO_ROOT/scripts/harden-ssh.sh"
check_eq "FEDORA_VERIFY_SCRIPT path" "$FEDORA_VERIFY_SCRIPT" "$REPO_ROOT/scripts/fedora/99-verify.sh"
check_eq "FEDORA_SYSTEM_UPDATE_SCRIPT path" "$FEDORA_SYSTEM_UPDATE_SCRIPT" "$REPO_ROOT/scripts/fedora/00-system-update.sh"
check_eq "HYPRLAND_VERIFY_SCRIPT path" "$HYPRLAND_VERIFY_SCRIPT" "$REPO_ROOT/scripts/fedora/verify-hyprland.sh"
check_eq "PENTEST_SCRIPT path" "$PENTEST_SCRIPT" "$REPO_ROOT/scripts/fedora/08-pentest.sh"
check_eq "PRUNE_LOGS_SCRIPT path" "$PRUNE_LOGS_SCRIPT" "$REPO_ROOT/scripts/maintenance/prune-logs.sh"
check_eq "VPS_VERIFY_SNAPSHOT path" "$VPS_VERIFY_SNAPSHOT" "/var/lib/vps-hunting/installer/install-vps.sh"

for path_var in CHECK_PARITY_SCRIPT CHECK_UPDATES_SCRIPT INSTALL_FEDORA_SCRIPT \
  INSTALL_HYPRLAND_SCRIPT INSTALL_VPS_SCRIPT HARDEN_SSH_SCRIPT \
  FEDORA_VERIFY_SCRIPT FEDORA_SYSTEM_UPDATE_SCRIPT HYPRLAND_VERIFY_SCRIPT \
  PENTEST_SCRIPT PRUNE_LOGS_SCRIPT; do
  path="${!path_var}"
  if [[ -f $path && ! -L $path ]]; then
    pass "$path_var points to a real file"
  else
    fail "$path_var points to a real file (missing: $path)"
  fi
done

# ---------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
(( TESTS_FAILED == 0 ))
