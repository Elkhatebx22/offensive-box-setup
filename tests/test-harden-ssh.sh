#!/usr/bin/env bash
# =============================================================================
#  test-harden-ssh.sh — non-destructive tests for harden-ssh.sh
#
#  Run as your normal user (no sudo, no network, no system changes):
#      bash tests/test-harden-ssh.sh
#
#  Uses temporary command stubs for read-only `status` and dry-run plan checks.
# =============================================================================
set -euo pipefail

TEST_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/harden-ssh.sh"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/offensive-box-setup-harden-ssh-tests.XXXXXX")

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

check_contains() {
  local desc=$1 haystack=$2 needle=$3
  if [[ $haystack == *"$needle"* ]]; then
    pass "$desc"
  else
    fail "$desc (missing: ${needle@Q})"
  fi
}

# ---------------------------------------------------------------------------
section "static guardrails"

if grep -Eq '/home/[A-Za-z0-9._-]+|\.ts\.net|eno1|FedoraWorkstation' "$SCRIPT"; then
  fail "harden-ssh.sh has no hardcoded user/host/interface/zone"
else
  pass "harden-ssh.sh has no hardcoded user/host/interface/zone"
fi

help_out="$("$SCRIPT" --help)"
check_contains "help documents --user" "$help_out" "--user NAME"
check_contains "help documents --dry-run" "$help_out" "--dry-run"
check_contains "help documents dynamic tailnet placeholder" "$help_out" "<tailnet-host>"

# ---------------------------------------------------------------------------
section "argument validation"

if "$SCRIPT" --user 'bad name' status >/dev/null 2>&1; then
  fail "invalid username is rejected"
else
  pass "invalid username is rejected"
fi
if "$SCRIPT" --user no-such-user-xyz status >/dev/null 2>&1; then
  fail "unknown username is rejected"
else
  pass "unknown username is rejected"
fi
if "$SCRIPT" --mode bogus status >/dev/null 2>&1; then
  fail "invalid --mode is rejected"
else
  pass "invalid --mode is rejected"
fi
if "$SCRIPT" --dry-run full >/dev/null 2>&1; then
  fail "non-root full run is refused"
else
  pass "non-root full run is refused"
fi

# ---------------------------------------------------------------------------
section "read-only status with fake commands"

STUB_BIN="$WORK/bin"
mkdir -p "$STUB_BIN"

cat > "$STUB_BIN/tailscale" <<'EOF'
#!/usr/bin/env bash
if [[ ${STUB_TAILSCALE_JSON_FAIL:-0} == 1 && " $* " == *" status --json "* ]]; then
  exit 1
fi
case " $* " in
  *" status --json "*)
    printf '{"Self":{"DNSName":"demo-node.tailnet.ts.net."},"Health":["SELinux is enabled; Tailscale SSH may not work. See https://tailscale.com/s/ssh-selinux"]}\n'
    ;;
  *" debug prefs "*) printf '{"RunSSH":true}\n' ;;
  *" debug netmap "*)
    case "${STUB_TAILSCALE_POLICY:-accept}" in
      check) printf '{"SSHPolicy":{"rules":[{"action":{"holdAndDelegate":"https://unused/machine/ssh/action/$SRC_NODE_ID"}}]}}\n' ;;
      none) printf '{"SSHPolicy":{"rules":[]}}\n' ;;
      *) printf '{"SSHPolicy":{"rules":[{"action":{"accept":true}}]}}\n' ;;
    esac
    ;;
  *" status --self=true --peers=false "*) printf '100.64.0.1  demo-node  user@  linux  -\n' ;;
  *) exit 1 ;;
esac
EOF
cat > "$STUB_BIN/hostname" <<'EOF'
#!/usr/bin/env bash
if [[ ${1:-} == "-f" ]]; then
  printf 'fallback-host.example.test\n'
else
  printf 'fake-host\n'
fi
EOF
cat > "$STUB_BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
printf 'active\n'
EOF
cat > "$STUB_BIN/firewall-cmd" <<'EOF'
#!/usr/bin/env bash
case " $* " in
  *" --get-active-zones "*) printf 'public\n  interfaces: eth0\ntailscale\n  interfaces: tailscale0\n' ;;
  *" --get-default-zone "*) printf 'public\n' ;;
  *" --query-service=ssh "*)
    if [[ " $* " == *" --zone=tailscale "* ]]; then
      exit 0
    fi
    exit 1
    ;;
  *) exit 1 ;;
esac
EOF
cat > "$STUB_BIN/getenforce" <<'EOF'
#!/usr/bin/env bash
printf 'Enforcing\n'
EOF
cat > "$STUB_BIN/sysctl" <<'EOF'
#!/usr/bin/env bash
case " $* " in
  *" net.ipv4.conf.all.rp_filter "*) printf '2\n' ;;
  *) printf '1\n' ;;
esac
EOF
cat > "$STUB_BIN/dnf" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$STUB_BIN/ss" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$STUB_BIN"/*

status_out="$(PATH="$STUB_BIN:$PATH" "$SCRIPT" --user "$(id -un)" status)"
check_contains "status resolves explicit target user" "$status_out" "Target user: $(id -un) ("
check_contains "status uses tailscale Self.DNSName with trailing dot stripped" "$status_out" "tailnet host: demo-node.tailnet.ts.net"
check_contains "status reports tailscale zone ssh enabled" "$status_out" "SSH service in tailscale zone: yes"
check_contains "status reports public zone ssh disabled" "$status_out" "SSH service in public zone: no/unknown"
check_contains "status reports rp_filter loose mode" "$status_out" "sysctl net.ipv4.conf.all.rp_filter=2"
check_contains "status reports accept-mode Tailscale SSH policy" "$status_out" "Tailscale SSH policy: accept"
check_contains "status reports Tailscale health warnings" "$status_out" "Tailscale health: SELinux is enabled; Tailscale SSH may not work."

check_out="$(PATH="$STUB_BIN:$PATH" STUB_TAILSCALE_POLICY=check "$SCRIPT" --user "$(id -un)" status)"
check_contains "status flags check-mode Tailscale SSH policy" "$check_out" "Tailscale SSH policy: check"
none_out="$(PATH="$STUB_BIN:$PATH" STUB_TAILSCALE_POLICY=none "$SCRIPT" --user "$(id -un)" status)"
check_contains "status flags missing Tailscale SSH rule" "$none_out" "Tailscale SSH policy: no SSH rule"

fallback_out="$(PATH="$STUB_BIN:$PATH" STUB_TAILSCALE_JSON_FAIL=1 "$SCRIPT" status)"
check_contains "status falls back to hostname -f when tailscale JSON fails" "$fallback_out" "tailnet host: fallback-host.example.test"

# ---------------------------------------------------------------------------
section "dry-run plan and direct-root guard"

if command -v unshare >/dev/null 2>&1 && unshare -r true >/dev/null 2>&1; then
  if PATH="$STUB_BIN:$PATH" unshare -r "$SCRIPT" status >/dev/null 2>&1; then
    fail "direct root without --user is refused"
  else
    pass "direct root without --user is refused"
  fi
  dry_out="$(PATH="$STUB_BIN:$PATH" unshare -r "$SCRIPT" --user "$(id -un)" full --dry-run 2>&1)"
  check_contains "dry-run prints the no-change plan" "$dry_out" "DRY RUN - planned actions (no changes):"
  check_contains "dry-run resolves target user" "$dry_out" "Target user: $(id -un) ("
  check_contains "dry-run keeps OpenSSH fallback in tailscale-ssh mode" "$dry_out" "tailscale set --ssh"
else
  printf 'skip - unshare -r is unavailable; direct-root dry-run not exercised\n'
fi

# ---------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
(( TESTS_FAILED == 0 ))
