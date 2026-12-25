#!/usr/bin/env bash
# harden-ssh.sh - full SSH/Tailscale/system hardening for Fedora.
#
# Idempotent remediation for the security audit findings:
#   - SSH/Tailscale access: Tailscale SSH (recommended) or key-only OpenSSH
#   - Firewall: ssh allowed only on tailscale0, optional LAN high-port tightening
#   - sysctl hardening (kptr_restrict, rp_filter=2 loose mode, etc.)
#   - Patches + automatic DNF5 security updates
#   - Verification summary, root-only checks, ACL instructions
#
# Run: sudo ./scripts/harden-ssh.sh full --mode tailscale-ssh   (recommended)
#      sudo ./scripts/harden-ssh.sh full --mode openssh        (after adding a phone key)
#      ./scripts/harden-ssh.sh status                           (read-only; best with sudo)
#      sudo ./scripts/harden-ssh.sh --user NAME full ...        (when run as root directly)
set -euo pipefail

USER_NAME=""
USER_HOME=""
USER_GROUP=""
AUTH_KEYS=""
TAILNET_HOST=""
SSHD_DROPIN="/etc/ssh/sshd_config.d/99-hardening.conf"
SSHD_BIN="/usr/sbin/sshd"
SYSCTL_FILE="/etc/sysctl.d/99-hardening.conf"
AUTO_CONF_DIR="/etc/dnf/automatic.conf.d"
AUTO_CONF="${AUTO_CONF_DIR}/99-security.conf"

COMMAND=""
SSH_MODE="tailscale-ssh"
CLOSE_LAN_PORTS=false
SKIP_PATCH=false
DO_REBOOT=false
DRY_RUN=false
SAW_OPTION=false

LAN_ZONE=""
LAN_IF=""
RUN_INIT=""
RUN_TS=""
BACKUP_DIR=""
LOG_FILE=""
REBOOT_NEEDED=0
REBOOT_REASON=""

usage() {
  cat <<'EOF'
Usage: sudo ./scripts/harden-ssh.sh <command> [options]

Commands:
  full               Apply full remediation (firewall, sysctl, SSH/Tailscale,
                     patches + automatic security updates, verification).
  openssh            Only harden OpenSSH (key-only, no root, AllowUsers <user>).
                     Requires a valid public key in ~<user>/.ssh/authorized_keys.
  tailscale-ssh      Only enable Tailscale SSH (tailscale set --ssh).
  disable-openssh    Disable/stop OpenSSH sshd after Tailscale SSH is verified.
  status             Read-only audit summary (works without root; best with sudo).

Options:
  --user NAME                    Target local user for the SSH key/home and
                                 AllowUsers (default: SUDO_USER when run via
                                 sudo, else the current user; required when run
                                 as root directly).
  --mode tailscale-ssh|openssh   SSH access path for `full` (default: tailscale-ssh).
  --close-lan-ports              Remove the detected LAN zone's broad
                                 1025-65535 tcp/udp allowance. May break LAN
                                 features/local dev servers.
  --skip-patch                   Do not run dnf upgrade or configure automatic
                                 security updates.
  --reboot                       Reboot automatically after a successful run if
                                 a newer kernel is installed.
  --dry-run                      Print the plan; change nothing.
  -h, --help                     Show this help.

Recommended flow:
  sudo ./scripts/harden-ssh.sh full --mode tailscale-ssh
  # add the ssh ACL rule in Tailscale admin console, test from phone:
  #   ssh <user>@<tailnet-host>
  sudo ./scripts/harden-ssh.sh disable-openssh

OpenSSH alternative:
  # on phone (Termux): ssh-keygen -t ed25519 -a 100
  #                    ssh-copy-id -i ~/.ssh/id_ed25519.pub <user>@<tailnet-host>
  sudo ./scripts/harden-ssh.sh full --mode openssh
EOF
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
warn() { printf 'WARN: %s\n' "$*" >&2; }
info() { printf '==> %s\n' "$*"; }

validate_user() {
  local name="$1" home group
  [[ -n "$name" ]] || die "empty username"
  [[ "$name" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "invalid username: ${name}"
  getent passwd "$name" >/dev/null 2>&1 || die "unknown user: ${name}"
  home="$(getent passwd "$name" | cut -d: -f6)"
  [[ -n "$home" ]] || die "cannot resolve home directory for ${name}"
  [[ -d "$home" ]] || die "home directory does not exist for ${name}: ${home}"
  group="$(id -gn "$name" 2>/dev/null || true)"
  [[ -n "$group" ]] || die "cannot resolve primary group for ${name}"
  USER_NAME="$name"
  USER_HOME="$home"
  USER_GROUP="$group"
  AUTH_KEYS="${USER_HOME}/.ssh/authorized_keys"
}

tailnet_host() {
  local dns=""
  if command -v tailscale >/dev/null 2>&1; then
    dns="$(tailscale status --json 2>/dev/null | python3 -c 'import json, sys; data = json.load(sys.stdin); print(str((data.get("Self") or {}).get("DNSName") or "").rstrip("."))' 2>/dev/null || true)"
  fi
  if [[ -z "$dns" ]]; then
    dns="$(hostname -f 2>/dev/null || hostname 2>/dev/null || true)"
  fi
  if [[ -z "$dns" ]]; then
    dns="localhost"
  fi
  printf '%s' "$dns"
}

resolve_target() {
  if [[ -z "$USER_NAME" ]]; then
    if [[ ${EUID} -eq 0 ]]; then
      if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        USER_NAME="$SUDO_USER"
      else
        die "running as root directly; specify the target user with --user NAME"
      fi
    else
      USER_NAME="$(id -un)"
    fi
  fi
  validate_user "$USER_NAME"
  TAILNET_HOST="$(tailnet_host)"
  [[ -n "$TAILNET_HOST" ]] || TAILNET_HOST="$(hostname 2>/dev/null || echo localhost)"
}

detect_lan_interface() {
  local iface=""
  iface="$(ip -o route show default 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "dev") { print $(i + 1); exit }}' || true)"
  if [[ -z "$iface" ]]; then
    iface="$(ip -o -4 addr show scope global 2>/dev/null | awk '$2 != "lo" && $2 != "tailscale0" { sub(/@.*/, "", $2); print $2; exit }' || true)"
  fi
  if [[ -z "$iface" ]]; then
    iface="$(ip -o link show up 2>/dev/null | awk -F': ' '$2 != "lo" && $2 !~ /^tailscale/ { sub(/@.*/, "", $2); print $2; exit }' || true)"
  fi
  printf '%s' "$iface"
}

detect_lan_zone() {
  local iface="$1" zone=""
  if [[ -n "$iface" ]]; then
    zone="$(firewall-cmd --get-zone-of-interface="$iface" 2>/dev/null || true)"
  fi
  if [[ "$zone" == "no zone" ]]; then
    zone=""
  fi
  if [[ -z "$zone" ]]; then
    zone="$(firewall-cmd --get-default-zone 2>/dev/null || true)"
  fi
  printf '%s' "$zone"
}

ensure_lan_context() {
  if [[ -z "$LAN_IF" ]]; then
    LAN_IF="$(detect_lan_interface)"
  fi
  if [[ -z "$LAN_IF" ]]; then
    warn "could not detect a non-tailnet LAN interface; refusing to guess"
    return 1
  fi
  if [[ -z "$LAN_ZONE" ]]; then
    LAN_ZONE="$(detect_lan_zone "$LAN_IF")"
  fi
  if [[ "$LAN_ZONE" == "tailscale" ]]; then
    warn "detected LAN interface ${LAN_IF} is in the tailscale zone; refusing to treat it as LAN"
    return 1
  fi
  if [[ -z "$LAN_ZONE" ]]; then
    warn "could not detect firewall zone for ${LAN_IF}; refusing to guess"
    return 1
  fi
  return 0
}

init_run() {
  [[ -z "$RUN_INIT" ]] || return 0
  RUN_INIT=1
  RUN_TS="$(date +%Y%m%d-%H%M%S)"
  BACKUP_DIR="/var/backups/system-hardening/${RUN_TS}"
  install -d -m 700 "$BACKUP_DIR"
  LOG_FILE="/var/log/system-hardening.log"
  exec > >(tee -a "$LOG_FILE") 2>&1
  info "System hardening · $(hostname) · ${RUN_TS}"
}

require_root() {
  [[ ${EUID} -eq 0 ]] || die "run with sudo: sudo $0 ${COMMAND:-<command>}"
  if ! $DRY_RUN; then
    init_run
  fi
}

backup_path() {
  local path="$1" rel
  [[ -e "$path" ]] || return 0
  rel="${path#/}"
  install -d -m 700 "${BACKUP_DIR}/$(dirname "$rel")" || return 1
  cp -a "$path" "${BACKUP_DIR}/${rel}" || return 1
  info "Backed up ${path} -> ${BACKUP_DIR}/${rel}"
}

write_root_file_atomic() {
  # write_root_file_atomic <dest> <mode> — write stdin to a temp file beside
  # dest, set root ownership/mode, and rename over dest without following a
  # symlink at the final path.
  local dest="$1" mode="$2" dir base tmp
  dir="$(dirname -- "$dest")"
  base="$(basename -- "$dest")"
  [[ ! -L "$dest" ]] || { warn "refusing symlinked destination: $dest"; return 1; }
  [[ ! -e "$dest" || -f "$dest" ]] || { warn "refusing non-regular destination: $dest"; return 1; }
  [[ -d "$dir" && ! -L "$dir" ]] || { warn "refusing missing or symlinked directory: $dir"; return 1; }
  tmp="$(mktemp "${dir}/.${base}.XXXXXX")" || { warn "failed to create temporary file in ${dir}"; return 1; }
  if ! cat > "$tmp"; then
    rm -f -- "$tmp"
    warn "failed to write temporary file for ${dest}"
    return 1
  fi
  if ! chmod "$mode" "$tmp" || ! chown root:root "$tmp"; then
    rm -f -- "$tmp"
    warn "failed to set ownership/mode on temporary file for ${dest}"
    return 1
  fi
  if ! mv -f -- "$tmp" "$dest"; then
    rm -f -- "$tmp"
    warn "failed to replace ${dest}"
    return 1
  fi
  return 0
}

sshd_effective() {
  "$SSHD_BIN" -T 2>/dev/null | grep -E '^(port|listenaddress|permitrootlogin|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|permitemptypasswords|gssapiauthentication|allowusers|allowgroups|maxauthtries) ' || true
}

verify_effective() {
  local effective="$1" expected
  for expected in \
    "passwordauthentication no" \
    "kbdinteractiveauthentication no" \
    "permitrootlogin no" \
    "permitemptypasswords no" \
    "pubkeyauthentication yes" \
    "gssapiauthentication no" \
    "maxauthtries 3" \
    "allowusers ${USER_NAME}"; do
    if ! grep -qixF "$expected" <<< "$effective"; then
      printf 'Effective config mismatch, wanted: %s\n' "$expected" >&2
      return 1
    fi
  done
  return 0
}

ts_ssh_enabled() {
  tailscale debug prefs 2>/dev/null | python3 -c 'import sys,json; d=json.load(sys.stdin); raise SystemExit(0 if d.get("RunSSH") is True else 1)' 2>/dev/null
}

ts_ssh_policy_mode() {
  tailscale debug netmap 2>/dev/null | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    print("unknown")
    raise SystemExit(0)
rules = ((data.get("SSHPolicy") or {}).get("rules") or [])
if not rules:
    print("none")
    raise SystemExit(0)
modes = set()
for rule in rules:
    action = (rule or {}).get("action") or {}
    if action.get("reject"):
        modes.add("reject")
    elif action.get("accept"):
        modes.add("accept")
    elif action.get("holdAndDelegate"):
        modes.add("check")
if "check" in modes:
    print("check")
elif "accept" in modes:
    print("accept")
elif "reject" in modes:
    print("reject")
else:
    print("unknown")
' 2>/dev/null || true
}

ts_health_warnings() {
  tailscale status --json 2>/dev/null | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    raise SystemExit(0)
for warning in data.get("Health") or []:
    if isinstance(warning, str) and warning.strip():
        print(warning.strip())
' 2>/dev/null || true
}

report_tailscale_ssh_status() {
  if ts_ssh_enabled 2>/dev/null; then
    local policy
    info "Tailscale SSH: enabled (RunSSH=true)"
    policy="$(ts_ssh_policy_mode || true)"
    case "$policy" in
      accept) info "Tailscale SSH policy: accept (no browser re-authentication required)" ;;
      check) info "Tailscale SSH policy: check (browser re-authentication required; change the tailnet ACL ssh action from check to accept)" ;;
      none) info "Tailscale SSH policy: no SSH rule in tailnet ACL (SSH access denied)" ;;
      reject) info "Tailscale SSH policy: reject" ;;
      *) info "Tailscale SSH policy: unknown/unavailable" ;;
    esac
  else
    info "Tailscale SSH: disabled (RunSSH=false)"
  fi
}

report_tailscale_health() {
  local warning
  while IFS= read -r warning; do
    [[ -n "$warning" ]] || continue
    info "Tailscale health: ${warning}"
  done < <(ts_health_warnings)
}

validate_ssh_paths() {
  local home_real ssh_dir ssh_real auth_real
  if [[ -z "$USER_HOME" || -z "$AUTH_KEYS" ]]; then
    warn "refusing SSH key path validation: target home/key paths are not initialized"
    return 1
  fi
  if [[ -L "$USER_HOME" ]]; then
    warn "refusing symlinked home directory: ${USER_HOME} (use a real directory, not a symlink)"
    return 1
  fi
  if [[ ! -d "$USER_HOME" ]]; then
    warn "refusing SSH key operations: home directory is not a directory: ${USER_HOME}"
    return 1
  fi
  home_real="$(realpath -e -- "$USER_HOME" 2>/dev/null)" || {
    warn "refusing SSH key operations: cannot resolve home directory: ${USER_HOME}"
    return 1
  }
  ssh_dir="${USER_HOME%/}/.ssh"
  if [[ -L "$ssh_dir" ]]; then
    warn "refusing symlinked .ssh directory: ${ssh_dir}"
    return 1
  fi
  if [[ ! -e "$ssh_dir" ]]; then
    warn "refusing SSH key operations: missing .ssh directory: ${ssh_dir}"
    return 1
  fi
  if [[ ! -d "$ssh_dir" ]]; then
    warn "refusing SSH key operations: .ssh path is not a directory: ${ssh_dir}"
    return 1
  fi
  ssh_real="$(realpath -e -- "$ssh_dir" 2>/dev/null)" || {
    warn "refusing SSH key operations: cannot resolve .ssh directory: ${ssh_dir}"
    return 1
  }
  if [[ "$ssh_real" != "${home_real%/}/.ssh" ]]; then
    warn "refusing .ssh path that escapes home directory: ${ssh_dir} -> ${ssh_real}"
    return 1
  fi
  if [[ -L "$AUTH_KEYS" ]]; then
    warn "refusing symlinked authorized_keys: ${AUTH_KEYS}"
    return 1
  fi
  if [[ ! -e "$AUTH_KEYS" ]]; then
    warn "refusing SSH key operations: authorized_keys is missing: ${AUTH_KEYS}"
    return 1
  fi
  if [[ ! -f "$AUTH_KEYS" ]]; then
    warn "refusing non-regular authorized_keys (not a regular file): ${AUTH_KEYS}"
    return 1
  fi
  auth_real="$(realpath -e -- "$AUTH_KEYS" 2>/dev/null)" || {
    warn "refusing SSH key operations: cannot resolve authorized_keys: ${AUTH_KEYS}"
    return 1
  }
  if [[ "$auth_real" != "${ssh_real}/authorized_keys" ]]; then
    warn "refusing authorized_keys path that escapes ${ssh_real}: ${AUTH_KEYS} -> ${auth_real}"
    return 1
  fi
  case "$auth_real" in
    "${home_real%/}/"*) ;;
    *)
      warn "refusing authorized_keys path outside home directory: ${AUTH_KEYS} -> ${auth_real}"
      return 1
      ;;
  esac
  return 0
}

valid_authorized_key() {
  validate_ssh_paths || return 1
  [[ -s "$AUTH_KEYS" ]] && grep -Eq '(^|[[:space:]])(ssh-(ed25519|rsa)|ecdsa-sha2-|sk-(ssh-ed25519|ecdsa-sha2-))[[:space:]]' "$AUTH_KEYS"
}

require_authorized_key() {
  if ! validate_ssh_paths; then
    warn "Refusing to read or modify SSH key paths; fix the error above and rerun."
    return 1
  fi
  if ! [[ -s "$AUTH_KEYS" ]] \
      || ! grep -Eq '(^|[[:space:]])(ssh-(ed25519|rsa)|ecdsa-sha2-|sk-(ssh-ed25519|ecdsa-sha2-))[[:space:]]' "$AUTH_KEYS"; then
    warn "no valid public key in ${AUTH_KEYS}."
    warn "On the phone (Termux): ssh-keygen -t ed25519 -a 100 && ssh-copy-id -i ~/.ssh/id_ed25519.pub ${USER_NAME}@${TAILNET_HOST}"
    warn "Or generate/import a key in Termius/Blink and paste its .pub line into ${AUTH_KEYS} (mode 600), then rerun."
    return 1
  fi
  return 0
}

detect_reboot_needed() {
  local running latest
  running="$(uname -r)"
  latest="$(rpm -q kernel-core --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' 2>/dev/null | sort -V | tail -n1 || true)"
  if [[ -n "$latest" && "$latest" != "$running" ]]; then
    REBOOT_NEEDED=1
    REBOOT_REASON="running kernel ${running}, newest installed ${latest}"
  else
    REBOOT_NEEDED=0
    REBOOT_REASON=""
  fi
}

# ---------------------------------------------------------------------------
# Steps
# ---------------------------------------------------------------------------

step_base_services() {
  local failed=0 unit
  for unit in firewalld auditd tailscaled; do
    if ! systemctl is-enabled --quiet "$unit"; then
      systemctl enable "$unit" || failed=1
    fi
    if ! systemctl is-active --quiet "$unit"; then
      systemctl start "$unit" || failed=1
    fi
  done
  (( failed == 0 )) || { warn "one or more base services failed to start/enable"; return 1; }
  info "Base services active/enabled: firewalld, auditd, tailscaled."
  return 0
}

port_spec_targets_ssh() {
  local spec="$1" ports proto start end
  [[ "$spec" == */* ]] || return 1
  ports="${spec%/*}"
  proto="${spec##*/}"
  [[ "$proto" == "tcp" ]] || return 1
  if [[ "$ports" == *-* ]]; then
    start="${ports%-*}"
    end="${ports#*-}"
    [[ "$start" =~ ^[0-9]+$ && "$end" =~ ^[0-9]+$ ]] || return 1
    (( 10#$start <= 22 && 22 <= 10#$end ))
  else
    [[ "$ports" =~ ^[0-9]+$ ]] && (( 10#$ports == 22 ))
  fi
}

rich_rule_allows_ssh() {
  local rule="$1" port proto
  [[ "$rule" =~ (^|[[:space:]])accept([[:space:]]|$) ]] || return 1
  if [[ "$rule" =~ service[[:space:]]+name=\"ssh\"([[:space:]]|$) \
      || "$rule" =~ service=\"ssh\"([[:space:]]|$) ]]; then
    return 0
  fi
  if [[ "$rule" =~ [[:space:]]port[[:space:]]+port=([^[:space:]]+) ]]; then
    port="${BASH_REMATCH[1]//\"/}"
  else
    return 1
  fi
  if [[ "$rule" =~ [[:space:]]protocol=([^[:space:]]+) ]]; then
    proto="${BASH_REMATCH[1]//\"/}"
  else
    return 1
  fi
  [[ "$proto" == "tcp" ]] || return 1
  port_spec_targets_ssh "${port}/tcp"
}

zone_ssh_issues() {
  # zone_ssh_issues <permanent:0|1> <zone>
  # Prints tab-separated "<kind>\t<value>" entries for SSH exposure.
  local permanent="$1" zone="$2"
  local -a fw=(firewall-cmd)
  if [[ "$permanent" == 1 ]]; then
    fw+=(--permanent)
  fi
  fw+=(--zone="$zone")
  local services ports rich line spec
  local -a words=()
  if ! services="$("${fw[@]}" --list-services 2>/dev/null)"; then
    warn "failed to query services for firewall zone ${zone}"
    return 1
  fi
  if [[ -n "$services" ]]; then
    read -r -a words <<< "$services"
    for spec in "${words[@]}"; do
      if [[ "$spec" == "ssh" ]]; then
        printf 'service\tssh\n'
      fi
    done
  fi
  if ! ports="$("${fw[@]}" --list-ports 2>/dev/null)"; then
    warn "failed to query ports for firewall zone ${zone}"
    return 1
  fi
  if [[ -n "$ports" ]]; then
    read -r -a words <<< "$ports"
    for spec in "${words[@]}"; do
      if port_spec_targets_ssh "$spec"; then
        printf 'port\t%s\n' "$spec"
      fi
    done
  fi
  if ! rich="$("${fw[@]}" --list-rich-rules 2>/dev/null)"; then
    warn "failed to query rich rules for firewall zone ${zone}"
    return 1
  fi
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    if rich_rule_allows_ssh "$line"; then
      printf 'rich\t%s\n' "$line"
    fi
  done <<< "$rich"
  return 0
}

remove_zone_ssh_exposures() {
  local zone="$1" issues kind value
  if ! issues="$(zone_ssh_issues 1 "$zone")"; then
    return 1
  fi
  while IFS=$'\t' read -r kind value; do
    [[ -n "$kind" ]] || continue
    case "$kind" in
      service)
        firewall-cmd --permanent --zone="$zone" --remove-service="$value" \
          || { warn "failed to remove service ${value} from zone ${zone}"; return 1; }
        ;;
      port)
        firewall-cmd --permanent --zone="$zone" --remove-port="$value" \
          || { warn "failed to remove port ${value} from zone ${zone}"; return 1; }
        ;;
      rich)
        firewall-cmd --permanent --zone="$zone" --remove-rich-rule="$value" \
          || { warn "failed to remove rich rule from zone ${zone}: ${value}"; return 1; }
        ;;
    esac
  done <<< "$issues"
  return 0
}

verify_zone_ssh_clean() {
  local permanent="$1" zone="$2" label="$3" issues line
  if ! issues="$(zone_ssh_issues "$permanent" "$zone")"; then
    warn "failed to verify firewall zone ${zone} for SSH exposure"
    return 1
  fi
  if [[ -n "$issues" ]]; then
    while IFS= read -r line; do
      [[ -n "$line" ]] || continue
      line="${line//$'\t'/ }"
      warn "ssh is still exposed in zone ${zone} after ${label}: ${line}"
    done <<< "$issues"
    return 1
  fi
  return 0
}

step_firewall() {
  command -v firewall-cmd >/dev/null 2>&1 || { warn "firewall-cmd not found"; return 1; }
  local _
  for _ in {1..10}; do
    ip link show tailscale0 >/dev/null 2>&1 && break
    sleep 1
  done
  ip link show tailscale0 >/dev/null 2>&1 || { warn "tailscale0 interface is missing"; return 1; }

  LAN_IF="$(detect_lan_interface)"
  ensure_lan_context || return 1
  info "LAN interface ${LAN_IF} (zone ${LAN_ZONE}); tailnet interface tailscale0 (zone tailscale)."

  if ! firewall-cmd --get-zones | tr ' ' '\n' | grep -qx tailscale; then
    firewall-cmd --permanent --new-zone=tailscale || return 1
  fi
  if ! firewall-cmd --permanent --zone=tailscale --query-service=ssh >/dev/null 2>&1; then
    firewall-cmd --permanent --zone=tailscale --add-service=ssh || return 1
  fi
  if ! firewall-cmd --permanent --zone=tailscale --query-interface=tailscale0 >/dev/null 2>&1; then
    firewall-cmd --permanent --zone=tailscale --add-interface=tailscale0 || return 1
  fi

  local zones zone
  if ! zones="$(firewall-cmd --get-zones)"; then
    warn "failed to list firewall zones"
    return 1
  fi
  for zone in $zones; do
    [[ -n "$zone" && "$zone" != "tailscale" ]] || continue
    remove_zone_ssh_exposures "$zone" || return 1
  done
  firewall-cmd --reload || return 1

  if ! firewall-cmd --zone=tailscale --query-service=ssh >/dev/null 2>&1; then
    warn "tailscale zone is not allowing ssh after reload"
    return 1
  fi
  for zone in $zones; do
    [[ -n "$zone" && "$zone" != "tailscale" ]] || continue
    verify_zone_ssh_clean 0 "$zone" "reload" || return 1
    verify_zone_ssh_clean 1 "$zone" "permanent config check" || return 1
  done
  info "Firewall OK: ssh allowed on tailscale0 only; not allowed on ${LAN_ZONE} (${LAN_IF})."
  return 0
}

step_close_lan_ports() {
  local port
  ensure_lan_context || return 1
  info "Removing broad LAN port ranges 1025-65535/{tcp,udp} from zone ${LAN_ZONE} (${LAN_IF})..."
  for port in "1025-65535/tcp" "1025-65535/udp"; do
    if firewall-cmd --permanent --zone="${LAN_ZONE}" --query-port="$port" >/dev/null 2>&1; then
      firewall-cmd --permanent --zone="${LAN_ZONE}" --remove-port="$port" || return 1
    fi
  done
  firewall-cmd --reload || return 1
  for port in "1025-65535/tcp" "1025-65535/udp"; do
    if firewall-cmd --zone="${LAN_ZONE}" --query-port="$port" >/dev/null 2>&1; then
      warn "port range ${port} is still open in ${LAN_ZONE}"
      return 1
    fi
  done
  info "Broad LAN high-port allowance removed from ${LAN_ZONE}. Re-add only required ports/services."
  return 0
}

step_sysctl() {
  info "Applying sysctl hardening to ${SYSCTL_FILE}..."
  [[ ! -L "$SYSCTL_FILE" ]] || { warn "refusing symlinked sysctl destination: ${SYSCTL_FILE}"; return 1; }
  [[ ! -e "$SYSCTL_FILE" || -f "$SYSCTL_FILE" ]] || { warn "refusing non-regular sysctl destination: ${SYSCTL_FILE}"; return 1; }
  backup_path "$SYSCTL_FILE" || { warn "failed to back up ${SYSCTL_FILE}"; return 1; }
  if ! write_root_file_atomic "$SYSCTL_FILE" 644 <<'EOF'
# Managed by offensive-box-setup/scripts/harden-ssh.sh
kernel.kptr_restrict = 1
kernel.dmesg_restrict = 1
kernel.yama.ptrace_scope = 1
kernel.randomize_va_space = 2
fs.protected_hardlinks = 1
fs.protected_symlinks = 1
fs.protected_fifos = 1
fs.protected_regular = 1
net.ipv4.ip_forward = 0
net.ipv4.conf.all.rp_filter = 2
net.ipv4.conf.default.rp_filter = 2
net.ipv6.conf.all.forwarding = 0
EOF
  then
    warn "failed to write ${SYSCTL_FILE}"
    return 1
  fi
  sysctl -p "$SYSCTL_FILE" >/dev/null || { warn "sysctl -p ${SYSCTL_FILE} failed"; return 1; }
  local kptr
  kptr="$(sysctl -n kernel.kptr_restrict 2>/dev/null || true)"
  [[ "$kptr" == "1" ]] || { warn "kernel.kptr_restrict is '${kptr}', expected 1"; return 1; }
  rp_filter="$(sysctl -n net.ipv4.conf.all.rp_filter 2>/dev/null || true)"
  [[ "$rp_filter" == "2" ]] || { warn "net.ipv4.conf.all.rp_filter is '${rp_filter}', expected 2"; return 1; }
  info "sysctl applied: kernel.kptr_restrict=${kptr}, net.ipv4.conf.all.rp_filter=${rp_filter}."
  return 0
}

step_patch() {
  info "Applying pending package updates (dnf -y upgrade --refresh)..."
  if ! dnf -y upgrade --refresh; then
    warn "dnf upgrade failed; check network/repos and rerun"
    return 1
  fi

  info "Configuring automatic DNF5 security updates..."
  if ! rpm -q dnf5-plugin-automatic >/dev/null 2>&1; then
    dnf -y install dnf5-plugin-automatic || { warn "failed to install dnf5-plugin-automatic"; return 1; }
  fi
  [[ ! -L "$AUTO_CONF_DIR" ]] || { warn "refusing symlinked directory: ${AUTO_CONF_DIR}"; return 1; }
  install -d -m 755 "$AUTO_CONF_DIR" || { warn "failed to create ${AUTO_CONF_DIR}"; return 1; }
  [[ ! -L "$AUTO_CONF" ]] || { warn "refusing symlinked destination: ${AUTO_CONF}"; return 1; }
  [[ ! -e "$AUTO_CONF" || -f "$AUTO_CONF" ]] || { warn "refusing non-regular destination: ${AUTO_CONF}"; return 1; }
  backup_path "$AUTO_CONF" || { warn "failed to back up ${AUTO_CONF}"; return 1; }
  if ! write_root_file_atomic "$AUTO_CONF" 644 <<'EOF'
[commands]
upgrade_type = security
apply_updates = yes
download_updates = yes
reboot = never
EOF
  then
    warn "failed to write ${AUTO_CONF}"
    return 1
  fi
  systemctl enable --now dnf5-automatic.timer || { warn "failed to enable dnf5-automatic.timer"; return 1; }
  systemctl is-enabled --quiet dnf5-automatic.timer || return 1
  systemctl is-active --quiet dnf5-automatic.timer || return 1
  info "Automatic security updates enabled (dnf5-automatic.timer, security advisories only, no auto-reboot)."
  return 0
}

# ---------------------------------------------------------------------------
# SSH / Tailscale modes
# ---------------------------------------------------------------------------

mode_openssh() {
  if $DRY_RUN; then
    require_root
    info "[dry-run] Would enforce key-only OpenSSH in ${SSHD_DROPIN} and restart sshd (requires ${AUTH_KEYS})."
    return 0
  fi
  [[ -x "$SSHD_BIN" ]] || { warn "sshd not found at ${SSHD_BIN}"; return 1; }
  require_authorized_key || return 1
  require_root
  validate_ssh_paths || return 1

  install -d -m 700 -o "$USER_NAME" -g "$USER_GROUP" "${USER_HOME%/}/.ssh" || return 1
  validate_ssh_paths || return 1
  chown "${USER_NAME}:${USER_GROUP}" "$AUTH_KEYS" || return 1
  chmod 600 "$AUTH_KEYS" || return 1
  info "Valid authorized key(s) present for ${USER_NAME}."

  local backup=""
  if [[ -f "$SSHD_DROPIN" ]]; then
    backup="/root/99-hardening.conf.bak.$(date +%Y%m%d-%H%M%S)"
    cp -a "$SSHD_DROPIN" "$backup" || return 1
    info "Backed up existing drop-in to ${backup}"
  fi
  backup_path "$SSHD_DROPIN" || { warn "failed to back up ${SSHD_DROPIN}"; return 1; }

  local dropin_dir
  dropin_dir="$(dirname -- "$SSHD_DROPIN")"
  install -d -m 755 "$dropin_dir" || return 1
  local tmp
  tmp="$(mktemp "${dropin_dir}/.99-hardening.XXXXXX")" || return 1
  if ! cat > "$tmp" <<EOF
# Managed by offensive-box-setup/scripts/harden-ssh.sh
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
PermitEmptyPasswords no
GSSAPIAuthentication no
AllowUsers ${USER_NAME}
MaxAuthTries 3
EOF
  then
    rm -f "$tmp"
    warn "failed to write temporary sshd drop-in"
    return 1
  fi
  chmod 600 "$tmp" || { rm -f "$tmp"; return 1; }
  chown root:root "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$SSHD_DROPIN" || { rm -f "$tmp"; return 1; }

  restore_dropin() {
    rm -f "$SSHD_DROPIN"
    if [[ -n "$backup" ]]; then cp -a "$backup" "$SSHD_DROPIN" || true; fi
  }

  if ! "$SSHD_BIN" -t; then
    restore_dropin
    warn "sshd config syntax test failed; change reverted, sshd not restarted"
    return 1
  fi

  local effective
  effective="$(sshd_effective)"
  if ! verify_effective "$effective"; then
    printf '%s\n' "$effective" >&2
    restore_dropin
    warn "effective config mismatch (another sshd_config.d file wins); change reverted, sshd not restarted"
    return 1
  fi

  systemctl restart sshd || { warn "sshd failed to restart"; return 1; }
  systemctl is-active --quiet sshd || { systemctl status sshd --no-pager -l || true; warn "sshd is not active"; return 1; }

  info "OpenSSH is hardened and restarted. Effective settings:"
  printf '%s\n' "$effective"
  info "TEST NOW from phone in a NEW session: ssh ${USER_NAME}@${TAILNET_HOST}"
  info "Do not close existing sessions until key-only login succeeds."
  info "Rollback: rm -f ${SSHD_DROPIN} && systemctl restart sshd"
  return 0
}

mode_tailscale_ssh() {
  require_root
  if $DRY_RUN; then
    info "[dry-run] Would run: tailscale set --ssh (RunSSH currently $(ts_ssh_enabled && echo true || echo false))."
    return 0
  fi
  command -v tailscale >/dev/null 2>&1 || { warn "tailscale command not found"; return 1; }
  systemctl is-enabled --quiet tailscaled || systemctl enable tailscaled || return 1
  systemctl is-active --quiet tailscaled || systemctl start tailscaled || return 1

  info "Enabling Tailscale SSH (tailscale set --ssh)..."
  # Use `tailscale set` (not `tailscale up`), which changes only --ssh and preserves
  # existing non-default prefs such as --accept-routes / --exit-node-allow-lan-access / --operator.
  if ! tailscale set --ssh; then
    warn "tailscale set --ssh failed; inspect 'tailscale debug prefs' and retry"
    return 1
  fi
  ts_ssh_enabled || { warn "RunSSH is still false; check 'tailscale status'"; return 1; }
  info "Tailscale SSH enabled on this node (RunSSH=true)."
  local policy
  policy="$(ts_ssh_policy_mode || true)"
  if [[ "$policy" == "check" ]]; then
    warn "Tailnet SSH policy is currently check mode; phone login will require browser re-authentication until the ACL action is changed to accept."
  fi

  cat <<EOF

REQUIRED - Tailscale admin console -> Access controls -> merge into policy JSON
(replace any existing check-mode SSH rule; check takes precedence over accept):

  "ssh": [
    {
      "action": "accept",
      "src": ["autogroup:member"],
      "dst": ["autogroup:self"],
      "users": ["autogroup:nonroot"]
    }
  ]

Save the policy, then from the phone (Tailscale ON; no SSH key or password needed):
    ssh ${USER_NAME}@${TAILNET_HOST}

OpenSSH sshd is still running as a fallback for now.
After Tailscale SSH works from the phone, run:
    sudo ./scripts/harden-ssh.sh disable-openssh
EOF
  return 0
}

sshd_unit_files_present() {
  local lines
  lines="$(systemctl list-unit-files --no-legend --type=service --type=socket \
    sshd.service sshd.socket 2>/dev/null || true)"
  [[ -n "$lines" ]] || return 0
  printf '%s\n' "$lines" \
    | awk '$1 == "sshd.service" || $1 == "sshd.socket" {print $1}' \
    | sort -u
}

active_sshd_instances() {
  local lines
  lines="$(systemctl list-units --type=service --state=active --plain --no-legend \
    'sshd@*.service' 2>/dev/null || true)"
  [[ -n "$lines" ]] || return 0
  printf '%s\n' "$lines" \
    | awk '$1 ~ /^sshd@[^[:space:]]+\.service$/ {print $1}' \
    | sort -u
}

ssh_tcp_22_listeners() {
  local out
  if ! out="$(ss -ltn 2>/dev/null)"; then
    return 2
  fi
  printf '%s\n' "$out" | awk 'NR > 1 && $4 ~ /:22$/ {print}'
}

verify_openssh_disabled() {
  local failures=0 present unit instances listeners line
  present="$(sshd_unit_files_present)"
  for unit in sshd.service sshd.socket; do
    if grep -qxF "$unit" <<< "$present"; then
      if systemctl is-active --quiet "$unit"; then
        warn "${unit} is still active"
        failures=$((failures + 1))
      fi
      if systemctl is-enabled --quiet "$unit"; then
        warn "${unit} is still enabled"
        failures=$((failures + 1))
      fi
    fi
  done
  instances="$(active_sshd_instances)"
  if [[ -n "$instances" ]]; then
    while IFS= read -r unit; do
      [[ -n "$unit" ]] || continue
      warn "${unit} is still active"
      failures=$((failures + 1))
    done <<< "$instances"
  fi
  if ! listeners="$(ssh_tcp_22_listeners)"; then
    warn "failed to check for TCP port 22 listeners with ss"
    failures=$((failures + 1))
  elif [[ -n "$listeners" ]]; then
    warn "TCP port 22 is still listening:"
    while IFS= read -r line; do
      [[ -n "$line" ]] || continue
      warn "  ${line}"
    done <<< "$listeners"
    failures=$((failures + 1))
  fi
  (( failures == 0 ))
}

mode_disable_openssh() {
  require_root
  if $DRY_RUN; then
    if ts_ssh_enabled; then
      info "[dry-run] Would disable/stop sshd.service and sshd.socket (where present)."
      info "[dry-run] Would stop active sshd@*.service instances."
      info "[dry-run] Would verify sshd.service/sshd.socket inactive+disabled, no active sshd@*.service instances, and no TCP port 22 listener (ss -ltn)."
    else
      info "[dry-run] Would refuse: Tailscale SSH is not enabled (RunSSH=false)."
    fi
    return 0
  fi
  ts_ssh_enabled || { warn "Tailscale SSH is not enabled (RunSSH=false); refusing to disable OpenSSH"; return 1; }
  info "Disabling/stopping OpenSSH sshd (Tailscale SSH stays enabled)..."
  local present unit instances failures=0
  present="$(sshd_unit_files_present)"
  for unit in sshd.service sshd.socket; do
    if grep -qxF "$unit" <<< "$present"; then
      if ! systemctl disable --now "$unit"; then
        warn "failed to stop/disable ${unit}"
        failures=$((failures + 1))
      fi
    fi
  done
  instances="$(active_sshd_instances)"
  if [[ -n "$instances" ]]; then
    while IFS= read -r unit; do
      [[ -n "$unit" ]] || continue
      if ! systemctl stop "$unit"; then
        warn "failed to stop ${unit}"
        failures=$((failures + 1))
      fi
    done <<< "$instances"
  fi
  if ! verify_openssh_disabled; then
    warn "OpenSSH is still exposed; fix the issues above and rerun."
    return 1
  fi
  if (( failures > 0 )); then
    warn "OpenSSH disable attempt had ${failures} failed command(s)."
    return 1
  fi
  info "OpenSSH disabled/stopped (no sshd.service/sshd.socket, active sshd@*.service instances, or TCP port 22 listener remaining)."
  info "Verify phone access: ssh ${USER_NAME}@${TAILNET_HOST}"
  info "Fallback if needed: sudo systemctl enable --now sshd.socket"
  return 0
}

# ---------------------------------------------------------------------------
# Status / full
# ---------------------------------------------------------------------------

print_summary() {
  local errors="$1"
  printf '\n'
  info "Summary"
  info "Target user: ${USER_NAME} (${USER_HOME}); tailnet host: ${TAILNET_HOST}"
  info "sshd: active=$(systemctl is-active sshd 2>&1 || true) enabled=$(systemctl is-enabled sshd 2>&1 || true)"
  report_tailscale_ssh_status
  report_tailscale_health
  info "firewalld: active=$(systemctl is-active firewalld 2>&1 || true) enabled=$(systemctl is-enabled firewalld 2>&1 || true)"
  info "auditd: active=$(systemctl is-active auditd 2>&1 || true) enabled=$(systemctl is-enabled auditd 2>&1 || true)"
  info "sysctl kernel.kptr_restrict=$(sysctl -n kernel.kptr_restrict 2>/dev/null || echo unknown)"
  info "sysctl net.ipv4.conf.all.rp_filter=$(sysctl -n net.ipv4.conf.all.rp_filter 2>/dev/null || echo unknown)"
  info "dnf5-automatic.timer: active=$(systemctl is-active dnf5-automatic.timer 2>&1 || true) enabled=$(systemctl is-enabled dnf5-automatic.timer 2>&1 || true)"
  if (( REBOOT_NEEDED == 1 )); then
    info "REBOOT NEEDED: ${REBOOT_REASON}"
  else
    info "Kernel: $(uname -r) (no pending kernel change detected)"
  fi
  if [[ "$SSH_MODE" == "tailscale-ssh" ]] && systemctl is-active --quiet sshd; then
    info "OpenSSH is still running as fallback. After phone test: sudo $0 disable-openssh"
  fi
  info "Errors: ${errors} | log: ${LOG_FILE:-n/a} | backups: ${BACKUP_DIR:-n/a}"
}

mode_full() {
  if ! $DRY_RUN && [[ "$SSH_MODE" == "openssh" ]]; then
    command -v sshd >/dev/null 2>&1 || [[ -x "$SSHD_BIN" ]] || die "openssh-server is not installed"
    require_authorized_key || die "OpenSSH mode needs a phone public key first; nothing changed"
  fi
  require_root

  # Preflight before changing anything
  command -v firewall-cmd >/dev/null 2>&1 || die "firewall-cmd not found (firewalld required)"
  command -v tailscale >/dev/null 2>&1 || die "tailscale not found"
  command -v dnf >/dev/null 2>&1 || die "dnf not found"

  if $DRY_RUN; then
    info "DRY RUN - planned actions (no changes):"
    info "Target user: ${USER_NAME} (${USER_HOME}); tailnet host: ${TAILNET_HOST}"
    printf '%s\n' \
      "  - ensure firewalld, auditd, tailscaled active+enabled" \
      "  - firewall: ssh allowed only on tailscale zone (tailscale0); remove ssh from all other zones" \
      "  - sysctl: write ${SYSCTL_FILE} (kptr_restrict=1 etc.)" \
      "  - SSH mode: ${SSH_MODE}"
    if [[ "$SSH_MODE" == "tailscale-ssh" ]]; then
      printf '%s\n' "      tailscale set --ssh (keeps OpenSSH fallback; disable manually after phone test)"
    else
      printf '%s\n' "      write ${SSHD_DROPIN}, validate sshd -t/-T, restart sshd (password auth off)"
    fi
    if $CLOSE_LAN_PORTS; then
      printf '%s\n' "  - remove 1025-65535/{tcp,udp} from LAN zone"
    else
      printf '%s\n' "  - keep existing LAN high-port policy (use --close-lan-ports to tighten)"
    fi
    if $SKIP_PATCH; then
      printf '%s\n' "  - skip package upgrade + automatic security updates"
    else
      printf '%s\n' "  - dnf -y upgrade --refresh; install/enable dnf5-plugin-automatic (security only)"
    fi
    if $DO_REBOOT; then
      printf '%s\n' "  - reboot at end if kernel update requires it"
    else
      printf '%s\n' "  - do not reboot automatically (run sudo reboot afterwards if needed)"
    fi
    return 0
  fi

  local errors=0
  info "Starting SSH hardening (mode: ${SSH_MODE}, backups: ${BACKUP_DIR})"
  detect_reboot_needed

  info "[1/5] Base services"
  if ! step_base_services; then errors=$((errors + 1)); fi

  info "[2/5] Firewall (tailscale-only SSH)"
  if ! step_firewall; then errors=$((errors + 1)); fi

  info "[3/5] sysctl hardening"
  if ! step_sysctl; then errors=$((errors + 1)); fi

  info "[4/5] SSH / Tailscale"
  if [[ "$SSH_MODE" == "tailscale-ssh" ]]; then
    if ! mode_tailscale_ssh; then errors=$((errors + 1)); fi
  else
    if ! mode_openssh; then errors=$((errors + 1)); fi
  fi

  if $CLOSE_LAN_PORTS; then
    info "[4b/5] Tighten LAN firewall ports"
    if ! step_close_lan_ports; then errors=$((errors + 1)); fi
  fi

  info "[5/5] Patches + automatic security updates"
  if $SKIP_PATCH; then
    info "Skipped by --skip-patch."
  else
    if ! step_patch; then errors=$((errors + 1)); fi
  fi

  detect_reboot_needed
  print_summary "$errors"

  if [[ "$SSH_MODE" == "openssh" ]]; then
    info "Next: test key-only login from phone in a NEW session, then confirm password auth no longer works (ssh -o PreferredAuthentications=password ...)."
  fi

  if $DO_REBOOT; then
    if (( errors == 0 && REBOOT_NEEDED == 1 )); then
      info "Rebooting: ${REBOOT_REASON}"
      sync
      systemctl reboot
    else
      info "Reboot skipped (errors=${errors}, reboot_needed=${REBOOT_NEEDED})."
    fi
  elif (( REBOOT_NEEDED == 1 )); then
    info "Reboot required to activate newest kernel: sudo reboot"
  fi

  if (( errors > 0 )); then
    warn "Completed with ${errors} error(s); see log: ${LOG_FILE}"
    return 1
  fi
  info "SSH hardening completed."
  return 0
}

mode_status() {
  info "Host: $(hostname) | $(uname -sr) | uptime: $(uptime -p 2>/dev/null || true)"
  info "Target user: ${USER_NAME} (${USER_HOME}); tailnet host: ${TAILNET_HOST}"
  info "SELinux: $(getenforce 2>/dev/null || echo unknown)"
  info "sshd: active=$(systemctl is-active sshd 2>&1 || true) enabled=$(systemctl is-enabled sshd 2>&1 || true)"
  if [[ ${EUID} -eq 0 ]]; then
    info "Effective sshd auth settings:"
    sshd_effective || true
  else
    info "Run with sudo to read effective sshd settings (config is root-only)."
  fi
  if command -v tailscale >/dev/null 2>&1; then
    report_tailscale_ssh_status
    local ts_line
    ts_line="$(tailscale status --self=true --peers=false 2>/dev/null | head -n 1 || true)"
    [[ -n "$ts_line" ]] || ts_line="unavailable"
    info "Tailnet: ${ts_line}"
    report_tailscale_health
  fi
  info "firewalld: active=$(systemctl is-active firewalld 2>&1 || true) enabled=$(systemctl is-enabled firewalld 2>&1 || true)"
  if command -v firewall-cmd >/dev/null 2>&1; then
    info "Firewall active zones:"
    firewall-cmd --get-active-zones 2>/dev/null || true
    local zone
    local -a zones=()
    mapfile -t zones < <(
      {
        firewall-cmd --get-active-zones 2>/dev/null | awk '/^[^[:space:]]/ {print $1}'
        firewall-cmd --get-default-zone 2>/dev/null || true
        printf '%s\n' tailscale
      } | awk 'NF' | sort -u
    )
    for zone in "${zones[@]}"; do
      info "SSH service in ${zone} zone: $(firewall-cmd --zone="$zone" --query-service=ssh >/dev/null 2>&1 && echo yes || echo no/unknown)"
    done
  fi
  info "auditd: active=$(systemctl is-active auditd 2>&1 || true) enabled=$(systemctl is-enabled auditd 2>&1 || true)"
  info "sysctl kernel.kptr_restrict=$(sysctl -n kernel.kptr_restrict 2>/dev/null || echo unknown)"
  info "sysctl net.ipv4.conf.all.rp_filter=$(sysctl -n net.ipv4.conf.all.rp_filter 2>/dev/null || echo unknown)"
  info "dnf5-automatic.timer: active=$(systemctl is-active dnf5-automatic.timer 2>&1 || true) enabled=$(systemctl is-enabled dnf5-automatic.timer 2>&1 || true)"
  local upd_out upd_rc upd_count
  if upd_out="$(timeout 25 dnf -q check-update 2>/dev/null)"; then
    upd_rc=0
  else
    upd_rc=$?
  fi
  if (( upd_rc == 0 || upd_rc == 100 )); then
    upd_count="$(printf '%s\n' "$upd_out" | awk 'NF==3 && $2 ~ /\.fc[0-9]+/ {print $1}' | sort -u | wc -l)"
    info "Pending updates: ${upd_count} package(s)"
  else
    info "Pending updates: unknown (dnf check failed or busy; rc=${upd_rc})"
  fi
  detect_reboot_needed
  if (( REBOOT_NEEDED == 1 )); then info "REBOOT NEEDED: ${REBOOT_REASON}"; else info "Kernel: $(uname -r) (no pending kernel change)"; fi
  info "Port 4000 listeners: $(ss -tln 2>/dev/null | grep -c ':4000 ' || true)"
}

# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  while (($# > 0)); do
    case "$1" in
      full|openssh|tailscale-ssh|disable-openssh|status)
        [[ -z "$COMMAND" ]] || die "multiple commands given"
        COMMAND="$1"
        shift
        ;;
      --mode)
        [[ $# -ge 2 ]] || die "--mode requires a value: tailscale-ssh or openssh"
        SSH_MODE="$2"
        SAW_OPTION=true
        shift 2
        ;;
      --mode=*)
        SSH_MODE="${1#*=}"
        SAW_OPTION=true
        shift
        ;;
      --user)
        [[ $# -ge 2 ]] || die "--user requires a value"
        USER_NAME="$2"
        SAW_OPTION=true
        shift 2
        ;;
      --user=*)
        USER_NAME="${1#*=}"
        SAW_OPTION=true
        shift
        ;;
      --close-lan-ports)
        CLOSE_LAN_PORTS=true
        SAW_OPTION=true
        shift
        ;;
      --skip-patch)
        SKIP_PATCH=true
        SAW_OPTION=true
        shift
        ;;
      --reboot)
        DO_REBOOT=true
        SAW_OPTION=true
        shift
        ;;
      --dry-run)
        DRY_RUN=true
        SAW_OPTION=true
        shift
        ;;
      -h|--help|help)
        usage
        exit 0
        ;;
      *)
        usage >&2
        exit 2
        ;;
    esac
  done

  case "$SSH_MODE" in
    tailscale-ssh|openssh) ;;
    *) die "invalid --mode '${SSH_MODE}' (use tailscale-ssh or openssh)" ;;
  esac

  if [[ -z "$COMMAND" ]]; then
    if $SAW_OPTION; then
      COMMAND="full"
    else
      usage
      exit 0
    fi
  fi

  resolve_target

  case "$COMMAND" in
    full) mode_full ;;
    openssh) mode_openssh ;;
    tailscale-ssh) mode_tailscale_ssh ;;
    disable-openssh) mode_disable_openssh ;;
    status) mode_status ;;
    *) usage >&2; exit 2 ;;
  esac
fi
