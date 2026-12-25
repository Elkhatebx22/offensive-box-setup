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
section "H1: reject symlinks and traversal in SSH key paths"

H1_BIN="$WORK/h1-bin"
H1_OK_BIN="$WORK/h1-ok-bin"
H1_LOG="$WORK/h1-root-ops.log"
mkdir -p "$H1_BIN" "$H1_OK_BIN"

cat > "$H1_BIN/sshd" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
for op in install chown chmod; do
  cat > "$H1_BIN/$op" <<'EOF'
#!/usr/bin/env bash
printf '%s %s\n' "${0##*/}" "$*" >> "$H1_ROOT_OPS_LOG"
exit 99
EOF
done
chmod +x "$H1_BIN"/*

cat > "$H1_OK_BIN/sshd" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  -t) exit 0 ;;
  -T)
    cat <<'OUT'
port 22
permitrootlogin no
passwordauthentication no
kbdinteractiveauthentication no
pubkeyauthentication yes
permitemptypasswords no
gssapiauthentication no
allowusers root
maxauthtries 3
OUT
    ;;
  *) exit 0 ;;
esac
EOF
cat > "$H1_OK_BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
case " $* " in
  *" restart sshd "*|*" is-active --quiet sshd "*) exit 0 ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$H1_OK_BIN"/*

h1_make_key() {
  local path=$1
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIH1TestKey fixture@example\n' > "$path"
  chmod 600 "$path"
}

h1_fixture() {
  local base=$1
  mkdir -p "$base/home/.ssh"
  chmod 700 "$base/home/.ssh"
  h1_make_key "$base/home/.ssh/authorized_keys"
}

h1_run_validate() {
  local home=$1 auth=$2
  bash -c '
    set -euo pipefail
    source "$1"
    USER_NAME=fixture
    USER_HOME="$2"
    AUTH_KEYS="$3"
    valid_authorized_key
  ' _ "$SCRIPT" "$home" "$auth"
}

h1_run_mode_openssh_reject() {
  local home=$1 auth=$2
  H1_ROOT_OPS_LOG="$H1_LOG" PATH="$H1_BIN:$PATH" bash -c '
    set -euo pipefail
    source "$1"
    USER_NAME=fixture
    USER_GROUP=fixture
    USER_HOME="$2"
    AUTH_KEYS="$3"
    SSHD_BIN="$4/sshd"
    DRY_RUN=false
    mode_openssh
  ' _ "$SCRIPT" "$home" "$auth" "$H1_BIN"
}

h1_expect_reject() {
  local desc=$1 home=$2 auth=$3 needle=$4
  local out rc
  : > "$H1_LOG"
  if out="$(h1_run_mode_openssh_reject "$home" "$auth" 2>&1)"; then
    rc=0
  else
    rc=$?
  fi
  if (( rc != 0 )); then
    pass "$desc"
  else
    fail "$desc (expected rejection)"
  fi
  check_contains "$desc reports why" "$out" "$needle"
  if [[ ! -s $H1_LOG ]]; then
    pass "$desc performs no root ownership/mode operations"
  else
    fail "$desc performed root operations: $(tr '\n' ';' < "$H1_LOG")"
  fi
}

h1_case="$WORK/h1-symlink-ssh"
mkdir -p "$h1_case/home" "$h1_case/outside-ssh"
h1_make_key "$h1_case/outside-ssh/authorized_keys"
ln -s "$h1_case/outside-ssh" "$h1_case/home/.ssh"
h1_expect_reject "H1 rejects symlinked .ssh before mutation" \
  "$h1_case/home" "$h1_case/home/.ssh/authorized_keys" "symlinked .ssh"

h1_case="$WORK/h1-symlink-key"
h1_fixture "$h1_case"
h1_make_key "$h1_case/outside_key"
rm -f "$h1_case/home/.ssh/authorized_keys"
ln -s "$h1_case/outside_key" "$h1_case/home/.ssh/authorized_keys"
h1_expect_reject "H1 rejects symlinked authorized_keys before mutation" \
  "$h1_case/home" "$h1_case/home/.ssh/authorized_keys" "symlinked authorized_keys"

h1_case="$WORK/h1-symlink-home"
h1_fixture "$h1_case"
ln -s "$h1_case/home" "$h1_case/home-link"
h1_expect_reject "H1 rejects symlinked target home before mutation" \
  "$h1_case/home-link" "$h1_case/home-link/.ssh/authorized_keys" "symlinked home"

h1_case="$WORK/h1-traversal"
mkdir -p "$h1_case/home/.ssh"
chmod 700 "$h1_case/home/.ssh"
h1_make_key "$h1_case/home/outside-authorized-keys"
h1_expect_reject "H1 rejects authorized_keys path traversal" \
  "$h1_case/home" "$h1_case/home/.ssh/../outside-authorized-keys" "escapes"

h1_case="$WORK/h1-non-regular"
mkdir -p "$h1_case/home/.ssh/authorized_keys"
chmod 700 "$h1_case/home/.ssh"
h1_expect_reject "H1 rejects non-regular authorized_keys before mutation" \
  "$h1_case/home" "$h1_case/home/.ssh/authorized_keys" "not a regular file"

h1_case="$WORK/h1-valid"
h1_fixture "$h1_case"
if h1_run_validate "$h1_case/home" "$h1_case/home/.ssh/authorized_keys" >/dev/null 2>&1; then
  pass "H1 accepts regular non-symlink authorized_keys"
else
  fail "H1 accepts regular non-symlink authorized_keys"
fi

if command -v unshare >/dev/null 2>&1 && unshare -r true >/dev/null 2>&1; then
  chmod 755 "$h1_case/home/.ssh"
  chmod 644 "$h1_case/home/.ssh/authorized_keys"
  if out="$(PATH="$H1_OK_BIN:$PATH" unshare -r bash -c '
      set -euo pipefail
      source "$1"
      USER_NAME=root
      USER_GROUP=root
      USER_HOME="$2/home"
      AUTH_KEYS="$2/home/.ssh/authorized_keys"
      SSHD_DROPIN="$2/etc/ssh/sshd_config.d/99-hardening.conf"
      SSHD_BIN="$3/sshd"
      DRY_RUN=false
      RUN_INIT=1
      mode_openssh
    ' _ "$SCRIPT" "$h1_case" "$H1_OK_BIN" 2>&1)"; then
    pass "H1 valid key layout succeeds through mocked mode_openssh"
  else
    fail "H1 valid key layout succeeds through mocked mode_openssh: ${out}"
  fi
  check_contains "H1 mode_openssh writes the managed drop-in" \
    "$(cat "$h1_case/etc/ssh/sshd_config.d/99-hardening.conf" 2>/dev/null || true)" \
    "AllowUsers root"
  if [[ $(stat -c '%a' "$h1_case/home/.ssh/authorized_keys") == 600 \
      && $(stat -c '%a' "$h1_case/home/.ssh") == 700 ]]; then
    pass "H1 valid mode_openssh tightens authorized_keys and .ssh modes"
  else
    fail "H1 valid mode_openssh tightens authorized_keys and .ssh modes"
  fi
else
  printf 'skip - unshare -r is unavailable; valid mode_openssh not exercised\n'
fi

# ---------------------------------------------------------------------------
section "H2: remove all SSH exposure outside the tailscale zone"

FW_BIN="$WORK/fw-bin"
mkdir -p "$FW_BIN"
cat > "$FW_BIN/ip" <<'EOF'
#!/usr/bin/env bash
case " $* " in
  *" link show tailscale0 "*) exit 0 ;;
  *" route show default "*) printf 'default via 192.0.2.1 dev eth0 proto dhcp src 192.0.2.10\n' ;;
  *) exit 1 ;;
esac
EOF
cat > "$FW_BIN/firewall-cmd" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
state=${FW_STUB_STATE:?}
log=${FW_STUB_LOG:?}
printf '%s\n' "$*" >> "$log"

perm=0
zone=""
action=""
arg=""
for a in "$@"; do
  case "$a" in
    --permanent) perm=1 ;;
    --zone=*) zone=${a#--zone=} ;;
    --get-zones) action=get-zones ;;
    --get-default-zone) action=get-default-zone ;;
    --get-zone-of-interface=*) action=zone-of-interface ;;
    --list-services) action=list-services ;;
    --list-ports) action=list-ports ;;
    --list-rich-rules) action=list-rich-rules ;;
    --query-service=*) action=query-service; arg=${a#--query-service=} ;;
    --add-service=*) action=add-service; arg=${a#--add-service=} ;;
    --remove-service=*) action=remove-service; arg=${a#--remove-service=} ;;
    --remove-port=*) action=remove-port; arg=${a#--remove-port=} ;;
    --remove-rich-rule=*) action=remove-rich-rule; arg=${a#--remove-rich-rule=} ;;
    --query-interface=*) action=query-interface; arg=${a#--query-interface=} ;;
    --add-interface=*) action=add-interface; arg=${a#--add-interface=} ;;
    --new-zone=*) action=new-zone; arg=${a#--new-zone=} ;;
    --reload) action=reload ;;
  esac
done

prefix=run
if (( perm == 1 )); then
  prefix=perm
fi

ensure_run_zone() {
  local z=$1 kind
  for kind in services ports rich interfaces; do
    if [[ ! -f "$state/run_${kind}_${z}" ]]; then
      if [[ -f "$state/perm_${kind}_${z}" ]]; then
        cp "$state/perm_${kind}_${z}" "$state/run_${kind}_${z}"
      else
        : > "$state/run_${kind}_${z}"
      fi
    fi
  done
}

list_words() {
  local file=$1
  if [[ -f $file ]]; then
    awk '{printf "%s%s", sep, $0; sep=" "} END {print ""}' "$file"
  else
    printf '\n'
  fi
}

remove_word() {
  local file=$1 word=$2 tok tmp
  [[ -f $file ]] || return 0
  tmp=$(mktemp "$state/.tmp.XXXXXX")
  while IFS= read -r tok; do
    [[ -n $tok && $tok != "$word" ]] || continue
    printf '%s\n' "$tok" >> "$tmp"
  done < "$file"
  mv "$tmp" "$file"
}

add_word() {
  local file=$1 word=$2
  touch "$file"
  if ! grep -qxF "$word" "$file"; then
    printf '%s\n' "$word" >> "$file"
  fi
}

export_probe() {
  local kind=$1
  local file="$state/${prefix}_${kind}_${zone}"
  if [[ $prefix == run ]]; then
    ensure_run_zone "$zone"
  fi
  printf '%s' "$file"
}

case "$action" in
  get-zones)
    list_words "$state/zones"
    ;;
  get-default-zone)
    printf 'public\n'
    ;;
  zone-of-interface)
    printf '%s\n' "${FW_STUB_LAN_ZONE:-public}"
    ;;
  new-zone)
    add_word "$state/zones" "$arg"
    for kind in services ports rich interfaces; do
      : > "$state/perm_${kind}_${arg}"
    done
    ;;
  query-service)
    file=$(export_probe services)
    grep -qxF "$arg" "$file"
    ;;
  add-service)
    [[ $perm == 1 ]] || { printf 'expected --permanent\n' >&2; exit 1; }
    add_word "$state/perm_services_${zone}" "$arg"
    ;;
  remove-service)
    [[ $perm == 1 ]] || { printf 'expected --permanent\n' >&2; exit 1; }
    remove_word "$state/perm_services_${zone}" "$arg"
    ;;
  list-services)
    file=$(export_probe services)
    list_words "$file"
    ;;
  list-ports)
    file=$(export_probe ports)
    list_words "$file"
    ;;
  list-rich-rules)
    file=$(export_probe rich)
    if [[ -s $file ]]; then
      cat "$file"
    fi
    ;;
  remove-port)
    [[ $perm == 1 ]] || { printf 'expected --permanent\n' >&2; exit 1; }
    remove_word "$state/perm_ports_${zone}" "$arg"
    ;;
  remove-rich-rule)
    [[ $perm == 1 ]] || { printf 'expected --permanent\n' >&2; exit 1; }
    file="$state/perm_rich_${zone}"
    tmp=$(mktemp "$state/.tmp.XXXXXX")
    if [[ -f $file ]]; then
      grep -vxF -- "$arg" "$file" > "$tmp" || true
    fi
    mv "$tmp" "$file"
    ;;
  query-interface)
    file=$(export_probe interfaces)
    grep -qxF "$arg" "$file"
    ;;
  add-interface)
    [[ $perm == 1 ]] || { printf 'expected --permanent\n' >&2; exit 1; }
    add_word "$state/perm_interfaces_${zone}" "$arg"
    ;;
  reload)
    while IFS= read -r z; do
      [[ -n $z ]] || continue
      for kind in services ports rich interfaces; do
        if [[ -f "$state/perm_${kind}_${z}" ]]; then
          cp "$state/perm_${kind}_${z}" "$state/run_${kind}_${z}"
        else
          : > "$state/run_${kind}_${z}"
        fi
      done
    done < "$state/zones"
    if [[ -n ${FW_STUB_LINGER_ZONE:-} ]]; then
      printf 'ssh\n' >> "$state/run_services_${FW_STUB_LINGER_ZONE}"
    fi
    ;;
  *)
    printf 'unsupported firewall-cmd invocation: %s\n' "$*" >&2
    exit 1
    ;;
esac
EOF
chmod +x "$FW_BIN"/*

fw_new_case() {
  local name=$1
  FW_CASE="$WORK/fw-$name"
  rm -rf "$FW_CASE"
  mkdir -p "$FW_CASE/state"
  FW_STATE="$FW_CASE/state"
  FW_LOG="$FW_CASE/firewall.log"
  : > "$FW_LOG"
  printf 'public tailscale\n' > "$FW_STATE/zones"
  printf 'ssh\n' > "$FW_STATE/perm_services_tailscale"
  printf 'tailscale0\n' > "$FW_STATE/perm_interfaces_tailscale"
  : > "$FW_STATE/perm_ports_tailscale"
  : > "$FW_STATE/perm_rich_tailscale"
  : > "$FW_STATE/perm_interfaces_public"
  : > "$FW_STATE/perm_services_public"
  : > "$FW_STATE/perm_ports_public"
  : > "$FW_STATE/perm_rich_public"
}

fw_run_step() {
  local state=$1 log=$2 linger=${3:-}
  (
    export FW_STUB_STATE="$state" FW_STUB_LOG="$log"
    if [[ -n $linger ]]; then
      export FW_STUB_LINGER_ZONE="$linger"
    fi
    PATH="$FW_BIN:$PATH" bash -c '
      set -euo pipefail
      source "$1"
      DRY_RUN=false
      RUN_INIT=1
      step_firewall
    ' _ "$SCRIPT"
  )
}

FW_LAST_OUT=""
FW_LAST_RC=0
fw_run_capture() {
  local linger=${1:-}
  : > "$FW_LOG"
  if FW_LAST_OUT="$(fw_run_step "$FW_STATE" "$FW_LOG" "$linger" 2>&1)"; then
    FW_LAST_RC=0
  else
    FW_LAST_RC=$?
  fi
}

fw_new_case service-only
printf 'ssh\nhttp\n' > "$FW_STATE/perm_services_public"
fw_run_capture
if (( FW_LAST_RC == 0 )); then
  pass "H2 removes ssh service from non-tailscale zone"
else
  fail "H2 removes ssh service from non-tailscale zone (rc=${FW_LAST_RC})"
fi
check_contains "H2 service removal command issued" "$(cat "$FW_LOG")" \
  "--permanent --zone=public --remove-service=ssh"
check_contains "H2 service-only case verifies after reload" "$FW_LAST_OUT" "Firewall OK"
if ! grep -qxF ssh "$FW_STATE/perm_services_public" \
    && grep -qxF http "$FW_STATE/perm_services_public"; then
  pass "H2 service removal preserves unrelated services"
else
  fail "H2 service removal preserves unrelated services"
fi

fw_new_case explicit-port
printf '22/tcp\n80/tcp\n' > "$FW_STATE/perm_ports_public"
fw_run_capture
if (( FW_LAST_RC == 0 )); then
  pass "H2 removes explicit TCP 22 port from non-tailscale zone"
else
  fail "H2 removes explicit TCP 22 port from non-tailscale zone (rc=${FW_LAST_RC})"
fi
check_contains "H2 explicit port removal command issued" "$(cat "$FW_LOG")" \
  "--permanent --zone=public --remove-port=22/tcp"
check_contains "H2 explicit-port case verifies after reload" "$FW_LAST_OUT" "Firewall OK"
if ! grep -qxF '22/tcp' "$FW_STATE/perm_ports_public" \
    && grep -qxF '80/tcp' "$FW_STATE/perm_ports_public"; then
  pass "H2 explicit port removal preserves other ports"
else
  fail "H2 explicit port removal preserves other ports"
fi

fw_new_case port-range
printf '20-25/tcp\n1025-65535/tcp\n22/udp\n' > "$FW_STATE/perm_ports_public"
fw_run_capture
if (( FW_LAST_RC == 0 )); then
  pass "H2 removes TCP port range containing 22"
else
  fail "H2 removes TCP port range containing 22 (rc=${FW_LAST_RC})"
fi
check_contains "H2 range removal command issued" "$(cat "$FW_LOG")" \
  "--permanent --zone=public --remove-port=20-25/tcp"
if ! grep -qxF '20-25/tcp' "$FW_STATE/perm_ports_public" \
    && grep -qxF '1025-65535/tcp' "$FW_STATE/perm_ports_public" \
    && grep -qxF '22/udp' "$FW_STATE/perm_ports_public"; then
  pass "H2 range removal keeps unrelated ranges and UDP 22"
else
  fail "H2 range removal keeps unrelated ranges and UDP 22"
fi

fw_new_case rich-service
rule='rule family="ipv4" source address="192.168.1.0/24" service name="ssh" accept'
printf '%s\n' "$rule" > "$FW_STATE/perm_rich_public"
fw_run_capture
if (( FW_LAST_RC == 0 )); then
  pass "H2 removes rich rule allowing ssh service"
else
  fail "H2 removes rich rule allowing ssh service (rc=${FW_LAST_RC})"
fi
check_contains "H2 rich service rule removal command issued" "$(cat "$FW_LOG")" \
  "--permanent --zone=public --remove-rich-rule=$rule"
check_contains "H2 rich-service case verifies after reload" "$FW_LAST_OUT" "Firewall OK"

fw_new_case rich-port-range
rule_port='rule family="ipv4" port port="22" protocol="tcp" accept'
rule_range='rule family="ipv4" source address="10.0.0.0/8" port port="20-30" protocol="tcp" accept'
rule_udp='rule family="ipv4" port port="22" protocol="udp" accept'
rule_drop='rule family="ipv4" service name="ssh" drop'
printf '%s\n' "$rule_port" "$rule_range" "$rule_udp" "$rule_drop" > "$FW_STATE/perm_rich_public"
fw_run_capture
if (( FW_LAST_RC == 0 )); then
  pass "H2 removes rich rules allowing TCP 22 and ranges containing 22"
else
  fail "H2 removes rich rules allowing TCP 22 and ranges containing 22 (rc=${FW_LAST_RC})"
fi
check_contains "H2 rich port rule removal command issued" "$(cat "$FW_LOG")" \
  "--permanent --zone=public --remove-rich-rule=$rule_port"
check_contains "H2 rich range rule removal command issued" "$(cat "$FW_LOG")" \
  "--permanent --zone=public --remove-rich-rule=$rule_range"
if grep -qxF "$rule_udp" "$FW_STATE/perm_rich_public" \
    && grep -qxF "$rule_drop" "$FW_STATE/perm_rich_public"; then
  pass "H2 rich rule cleanup keeps non-allowing/non-TCP rules"
else
  fail "H2 rich rule cleanup keeps non-allowing/non-TCP rules"
fi

fw_new_case clean
printf 'dhcpv6-client\nmdns\n' > "$FW_STATE/perm_services_public"
printf '80/tcp\n2222/tcp\n' > "$FW_STATE/perm_ports_public"
printf '%s\n' "$rule_drop" > "$FW_STATE/perm_rich_public"
fw_run_capture
if (( FW_LAST_RC == 0 )); then
  pass "H2 clean zone succeeds without removals"
else
  fail "H2 clean zone succeeds without removals (rc=${FW_LAST_RC})"
fi
if ! grep -q -- '--remove-' "$FW_LOG"; then
  pass "H2 clean zone issues no removal commands"
else
  fail "H2 clean zone issued unexpected removal commands"
fi
check_contains "H2 clean case verifies after reload" "$FW_LAST_OUT" "Firewall OK"

fw_new_case post-reload-failure
printf 'ssh\n' > "$FW_STATE/perm_services_public"
fw_run_capture public
if (( FW_LAST_RC != 0 )); then
  pass "H2 fails when ssh exposure remains after reload"
else
  fail "H2 fails when ssh exposure remains after reload"
fi
check_contains "H2 post-reload failure reports remaining exposure" \
  "$FW_LAST_OUT" "still exposed in zone public"
if [[ "$FW_LAST_OUT" != *"Firewall OK"* ]]; then
  pass "H2 post-reload failure suppresses success message"
else
  fail "H2 post-reload failure printed success message"
fi

# ---------------------------------------------------------------------------
section "H4: disable socket-activated and instantiated OpenSSH units"

H4_BIN="$WORK/h4-bin"
mkdir -p "$H4_BIN"
cat > "$H4_BIN/tailscale" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
state=${H4_STUB_STATE:?}
if [[ ${1:-} == debug && ${2:-} == prefs ]]; then
  if [[ -f "$state/tailscale_ssh" && $(cat "$state/tailscale_ssh") == yes ]]; then
    printf '{"RunSSH":true}\n'
  else
    printf '{"RunSSH":false}\n'
  fi
  exit 0
fi
exit 1
EOF
cat > "$H4_BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
state=${H4_STUB_STATE:?}
log=${H4_STUB_LOG:?}
sf() { printf '%s/%s' "$state" "$1"; }
is_yes() { [[ -f $(sf "$1") && $(cat "$(sf "$1")") == yes ]]; }
set_state() { printf '%s\n' "$2" > "$(sf "$1")"; }
printf '%s\n' "$*" >> "$log"
cmd=${1:-}
if [[ $# -gt 0 ]]; then
  shift
fi

case "$cmd" in
  list-unit-files)
    if is_yes service_present; then
      if is_yes service_enabled; then
        printf 'sshd.service enabled enabled\n'
      else
        printf 'sshd.service disabled disabled\n'
      fi
    fi
    if is_yes socket_present; then
      if is_yes socket_enabled; then
        printf 'sshd.socket enabled enabled\n'
      else
        printf 'sshd.socket disabled disabled\n'
      fi
    fi
    exit 0
    ;;
  list-units)
    if is_yes instance_present && is_yes instance_active; then
      printf 'sshd@demo.service loaded active running OpenSSH server daemon\n'
    fi
    exit 0
    ;;
  disable)
    unit=""
    for a in "$@"; do
      if [[ $a != --now ]]; then
        unit=$a
      fi
    done
    if [[ -f $(sf refuse_disable_unit) ]] && grep -qxF "$unit" "$(sf refuse_disable_unit)"; then
      printf 'Failed to disable unit %s: operation refused\n' "$unit" >&2
      exit 1
    fi
    case "$unit" in
      sshd.service|sshd)
        set_state service_enabled no
        set_state service_active no
        ;;
      sshd.socket)
        set_state socket_enabled no
        set_state socket_active no
        ;;
      *)
        printf 'unexpected disable unit: %s\n' "$unit" >&2
        exit 1
        ;;
    esac
    exit 0
    ;;
  stop)
    unit=${1:-}
    if [[ -f $(sf refuse_stop_unit) ]] && grep -qxF "$unit" "$(sf refuse_stop_unit)"; then
      printf 'Failed to stop unit %s: operation refused\n' "$unit" >&2
      exit 1
    fi
    if [[ $unit == sshd@*.service ]]; then
      set_state instance_active no
      exit 0
    fi
    printf 'unexpected stop unit: %s\n' "$unit" >&2
    exit 1
    ;;
  is-active)
    unit=${*: -1}
    case "$unit" in
      sshd.service|sshd)
        if is_yes service_active; then exit 0; else exit 3; fi
        ;;
      sshd.socket)
        if is_yes socket_active; then exit 0; else exit 3; fi
        ;;
      sshd@*.service)
        if is_yes instance_active; then exit 0; else exit 3; fi
        ;;
      *) exit 4 ;;
    esac
    ;;
  is-enabled)
    unit=${*: -1}
    case "$unit" in
      sshd.service|sshd)
        if is_yes service_enabled; then exit 0; else exit 1; fi
        ;;
      sshd.socket)
        if is_yes socket_enabled; then exit 0; else exit 1; fi
        ;;
      *) exit 1 ;;
    esac
    ;;
  *)
    printf 'unsupported systemctl invocation: %s\n' "$cmd $*" >&2
    exit 1
    ;;
esac
EOF
cat > "$H4_BIN/ss" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
state=${H4_STUB_STATE:?}
sf() { printf '%s/%s' "$state" "$1"; }
is_yes() { [[ -f $(sf "$1") && $(cat "$(sf "$1")") == yes ]]; }
printf 'State Recv-Q Send-Q Local Address:Port Peer Address:Port Process\n'
listening=0
if is_yes service_present && is_yes service_active; then listening=1; fi
if is_yes socket_present && is_yes socket_active; then listening=1; fi
if is_yes instance_present && is_yes instance_active; then listening=1; fi
if is_yes stray_listener; then listening=1; fi
if (( listening == 1 )); then
  printf 'LISTEN 0 128 0.0.0.0:22 0.0.0.0:*\n'
fi
exit 0
EOF
chmod +x "$H4_BIN"/*

h4_new_case() {
  local name=$1
  H4_CASE="$WORK/h4-$name"
  rm -rf "$H4_CASE"
  mkdir -p "$H4_CASE/state"
  H4_STATE="$H4_CASE/state"
  H4_LOG="$H4_CASE/systemctl.log"
  : > "$H4_LOG"
  local flag
  for flag in service_present service_enabled service_active \
      socket_present socket_enabled socket_active \
      instance_present instance_active stray_listener; do
    printf 'no\n' > "$H4_STATE/$flag"
  done
  printf 'yes\n' > "$H4_STATE/tailscale_ssh"
  : > "$H4_STATE/refuse_disable_unit"
  : > "$H4_STATE/refuse_stop_unit"
}

h4_enable_service() {
  printf 'yes\n' > "$H4_STATE/service_present"
  printf 'yes\n' > "$H4_STATE/service_enabled"
  printf 'yes\n' > "$H4_STATE/service_active"
}

h4_enable_socket() {
  printf 'yes\n' > "$H4_STATE/socket_present"
  printf 'yes\n' > "$H4_STATE/socket_enabled"
  printf 'yes\n' > "$H4_STATE/socket_active"
}

h4_enable_instance() {
  printf 'yes\n' > "$H4_STATE/instance_present"
  printf 'yes\n' > "$H4_STATE/instance_active"
}

H4_LAST_OUT=""
H4_LAST_RC=0
h4_run_capture() {
  local dry=${1:-false}
  : > "$H4_LOG"
  if H4_LAST_OUT="$(H4_STUB_STATE="$H4_STATE" H4_STUB_LOG="$H4_LOG" \
      PATH="$H4_BIN:$PATH" unshare -r bash -c '
        set -euo pipefail
        source "$1"
        USER_NAME=fixture
        USER_HOME=/tmp/fixture
        TAILNET_HOST=demo-node
        RUN_INIT=1
        DRY_RUN="$2"
        mode_disable_openssh
      ' _ "$SCRIPT" "$dry" 2>&1)"; then
    H4_LAST_RC=0
  else
    H4_LAST_RC=$?
  fi
}

if command -v unshare >/dev/null 2>&1 && unshare -r true >/dev/null 2>&1; then
  h4_new_case dry-run
  h4_enable_service
  h4_enable_socket
  h4_enable_instance
  h4_run_capture true
  if (( H4_LAST_RC == 0 )); then
    pass "H4 dry-run succeeds"
  else
    fail "H4 dry-run succeeds (rc=${H4_LAST_RC})"
  fi
  check_contains "H4 dry-run lists sshd.service" "$H4_LAST_OUT" "sshd.service"
  check_contains "H4 dry-run lists sshd.socket" "$H4_LAST_OUT" "sshd.socket"
  check_contains "H4 dry-run lists instantiated units" "$H4_LAST_OUT" "sshd@*.service"
  check_contains "H4 dry-run lists listener check" "$H4_LAST_OUT" "TCP port 22"
  if [[ ! -s $H4_LOG ]]; then
    pass "H4 dry-run makes no systemctl changes"
  else
    fail "H4 dry-run called systemctl: $(tr '\n' ';' < "$H4_LOG")"
  fi

  h4_new_case service-only
  h4_enable_service
  h4_run_capture
  if (( H4_LAST_RC == 0 )); then
    pass "H4 disables service-only sshd"
  else
    fail "H4 disables service-only sshd (rc=${H4_LAST_RC})"
  fi
  check_contains "H4 service-only disables sshd.service" "$(cat "$H4_LOG")" \
    "disable --now sshd.service"
  check_contains "H4 service-only reports success after verification" \
    "$H4_LAST_OUT" "OpenSSH disabled/stopped"

  h4_new_case socket-only
  h4_enable_socket
  h4_run_capture
  if (( H4_LAST_RC == 0 )); then
    pass "H4 disables socket-only sshd.socket"
  else
    fail "H4 disables socket-only sshd.socket (rc=${H4_LAST_RC})"
  fi
  check_contains "H4 socket-only disables sshd.socket" "$(cat "$H4_LOG")" \
    "disable --now sshd.socket"
  check_contains "H4 socket-only reports success after verification" \
    "$H4_LAST_OUT" "OpenSSH disabled/stopped"

  h4_new_case both
  h4_enable_service
  h4_enable_socket
  h4_run_capture
  if (( H4_LAST_RC == 0 )); then
    pass "H4 disables both sshd.service and sshd.socket"
  else
    fail "H4 disables both sshd.service and sshd.socket (rc=${H4_LAST_RC})"
  fi
  check_contains "H4 both-case disables sshd.service" "$(cat "$H4_LOG")" \
    "disable --now sshd.service"
  check_contains "H4 both-case disables sshd.socket" "$(cat "$H4_LOG")" \
    "disable --now sshd.socket"

  h4_new_case instantiated
  h4_enable_service
  h4_enable_instance
  h4_run_capture
  if (( H4_LAST_RC == 0 )); then
    pass "H4 stops active sshd@*.service instance"
  else
    fail "H4 stops active sshd@*.service instance (rc=${H4_LAST_RC})"
  fi
  check_contains "H4 stops active instance unit" "$(cat "$H4_LOG")" \
    "stop sshd@demo.service"
  check_contains "H4 instantiated case reports success" "$H4_LAST_OUT" \
    "OpenSSH disabled/stopped"

  h4_new_case refused
  h4_enable_service
  printf 'sshd.service\n' > "$H4_STATE/refuse_disable_unit"
  h4_run_capture
  if (( H4_LAST_RC != 0 )); then
    pass "H4 fails when systemctl refuses disable"
  else
    fail "H4 fails when systemctl refuses disable"
  fi
  check_contains "H4 refused disable reports service still active" \
    "$H4_LAST_OUT" "sshd.service is still active"
  check_contains "H4 refused disable reports service still enabled" \
    "$H4_LAST_OUT" "sshd.service is still enabled"
  if [[ "$H4_LAST_OUT" != *"OpenSSH disabled/stopped"* ]]; then
    pass "H4 refused disable suppresses success message"
  else
    fail "H4 refused disable printed success message"
  fi

  h4_new_case listener
  h4_enable_service
  printf 'yes\n' > "$H4_STATE/stray_listener"
  h4_run_capture
  if (( H4_LAST_RC != 0 )); then
    pass "H4 fails when TCP 22 listener remains"
  else
    fail "H4 fails when TCP 22 listener remains"
  fi
  check_contains "H4 listener failure reports remaining exposure" \
    "$H4_LAST_OUT" "TCP port 22 is still listening"
  if [[ "$H4_LAST_OUT" != *"OpenSSH disabled/stopped"* ]]; then
    pass "H4 listener failure suppresses success message"
  else
    fail "H4 listener failure printed success message"
  fi

  h4_new_case clean
  h4_run_capture
  if (( H4_LAST_RC == 0 )); then
    pass "H4 clean shutdown succeeds with no OpenSSH units present"
  else
    fail "H4 clean shutdown succeeds with no OpenSSH units present (rc=${H4_LAST_RC})"
  fi
  if ! grep -Eq '(^| )(disable|stop)( |$)' "$H4_LOG"; then
    pass "H4 clean shutdown invokes no mutating systemctl commands"
  else
    fail "H4 clean shutdown invoked mutations: $(tr '\n' ';' < "$H4_LOG")"
  fi
  check_contains "H4 clean shutdown reports verified success" "$H4_LAST_OUT" \
    "OpenSSH disabled/stopped"
else
  printf 'skip - unshare -r is unavailable; disable-openssh mutation tests not exercised\n'
fi

# ---------------------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$TESTS_PASSED" "$TESTS_FAILED"
(( TESTS_FAILED == 0 ))
