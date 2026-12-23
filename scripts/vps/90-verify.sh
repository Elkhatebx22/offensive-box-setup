#!/usr/bin/env bash
# 90-verify.sh — read-only PASS/FAIL/WARN report for the installed toolset.
set -Eeuo pipefail

_src="${BASH_SOURCE[0]}"
if [[ "$_src" == */* ]]; then _dir="${_src%/*}"; else _dir="."; fi
SCRIPT_DIR="$(cd "$_dir/../.." && pwd)"
# shellcheck source=../../lib/vps/common.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/vps/common.sh"

if [[ ${EUID:-$(id -u)} -eq 0 ]] && (( ! DRY_RUN )); then
  die "Verification must run as an unprivileged user such as '$HUNTER_USER', not root."
fi

init_logging "verify"

if (( DRY_RUN )); then
  log "[dry-run] verification skipped (nothing installed)"
  exit 0
fi

PASS_COUNT=0
FAIL_COUNT=0
WARN_COUNT=0

pass() {
  printf 'PASS  %s\n' "$*"
  PASS_COUNT=$((PASS_COUNT + 1))
}

fail() {
  printf 'FAIL  %s\n' "$*"
  FAIL_COUNT=$((FAIL_COUNT + 1))
}

warnv() {
  printf 'WARN  %s\n' "$*"
  WARN_COUNT=$((WARN_COUNT + 1))
}

verify_env_path="$BIN_DIR:/usr/local/go/bin:/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin"
make_temp_dir verify
verify_home="$TMP_PATH"

check_packages() {
  local pkg
  if ! command -v dpkg-query >/dev/null 2>&1; then
    warnv "dpkg-query not available; skipping apt package checks"
    return 0
  fi
  while IFS= read -r pkg; do
    [[ -z "$pkg" || "$pkg" == \#* ]] && continue
    if [[ "$(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null || true)" == "install ok installed" ]]; then
      pass "package $pkg"
    else
      fail "package $pkg not installed"
    fi
  done < <(list_apt_packages)
}

check_hunter() {
  local actual_home
  if id -u "$HUNTER_USER" >/dev/null 2>&1; then
    actual_home="$(getent passwd "$HUNTER_USER" | cut -d: -f6)"
    if [[ "$actual_home" == "$HUNTER_HOME" ]]; then
      pass "runtime user $HUNTER_USER (home $HUNTER_HOME)"
    else
      fail "runtime user $HUNTER_USER has home '$actual_home' (expected $HUNTER_HOME)"
    fi
  else
    fail "runtime user $HUNTER_USER not found"
  fi
  if getent group "$HUNTER_GROUP" >/dev/null 2>&1; then
    pass "runtime group $HUNTER_GROUP"
  else
    fail "runtime group $HUNTER_GROUP not found"
  fi
}

check_go() {
  local go_ver
  if [[ -x /usr/local/go/bin/go ]]; then
    go_ver="$(env -i PATH="$verify_env_path" LANG=C.UTF-8 LC_ALL=C.UTF-8 \
      /usr/local/go/bin/go version 2>&1 || true)"
    if [[ "$go_ver" == *"go${GO_VERSION}"* ]]; then
      pass "go toolchain: $go_ver"
    else
      fail "go toolchain: expected go${GO_VERSION}, got: $go_ver"
    fi
  else
    fail "go toolchain not found at /usr/local/go/bin/go"
  fi
  if [[ -L /usr/local/bin/go && "$(readlink /usr/local/bin/go)" == "/usr/local/go/bin/go" ]]; then
    pass "go symlink present at /usr/local/bin/go"
  else
    warnv "go symlink missing or unexpected at /usr/local/bin/go"
  fi
}

check_tools() {
  local name type version source entry deps stage workdir verify_cmd
  local key out state cmd_path
  # shellcheck disable=SC2034
  while IFS=$'\t' read -r name type version source entry deps stage workdir verify_cmd; do
    [[ -z "$name" || "$name" == \#* || -z "$type" ]] && continue
    if ! cmd_path="$(command -v "$name" 2>/dev/null)"; then
      fail "$name ($stage) not found in PATH"
      continue
    fi
    key="$(tool_stamp_key "$type" "$source" "$version" "$name" "$entry" "$deps" "$workdir")"
    state="ok"
    if ! stamp_matches "$name" "$key" "$cmd_path"; then
      state="unmanaged"
    fi
    out=""
    if out="$(timeout 15 env -i \
      "PATH=$verify_env_path" \
      "HOME=$verify_home" \
      "USER=${USER:-$(id -un)}" \
      "LOGNAME=${LOGNAME:-$(id -un)}" \
      "LANG=C.UTF-8" \
      "LC_ALL=C.UTF-8" \
      "TERM=dumb" \
      "NO_COLOR=1" \
      "PYTHONNOUSERSITE=1" \
      "PYTHONDONTWRITEBYTECODE=1" \
      "PYTHONWARNINGS=ignore::SyntaxWarning" \
      "TMPDIR=$verify_home" \
      bash --noprofile --norc -c "$verify_cmd" 2>&1)"; then
      out="$(printf '%s\n' "$out" \
        | sed -E $'s/\033\\[[0-9;]*[A-Za-z]//g' \
        | grep -v -E 'SyntaxWarning|invalid escape sequence|^[[:space:]]*$' \
        | head -n 1 || true)"
      out="${out//$'\r'/}"
      if [[ "$state" == "unmanaged" ]]; then
        warnv "$name installed but stamp does not match pin ($version)"
      else
        pass "$name ($version) -> ${out:-ok}"
      fi
    else
      if [[ "$state" == "unmanaged" ]]; then
        warnv "$name present, stamp mismatch, and verify command failed: $verify_cmd"
      else
        warnv "$name present but verify command failed: $verify_cmd"
      fi
    fi
  done < <(manifest_lines)
}

check_extras() {
  local gf_count seclists_dir tpl_dir tpl_found got got_sha
  local assetnote_dir assetnote_file assetnote_url assetnote_sha assetnote_count=0 assetnote_bad=0
  local key massdns_path

  if massdns_path="$(command -v massdns 2>/dev/null)"; then
    key="gitmake|${MASSDNS_URL}@${MASSDNS_REF}"
    if stamp_matches "massdns" "$key" "$massdns_path"; then
      pass "massdns on PATH"
    else
      warnv "massdns present but stamp does not match pin (${MASSDNS_REF:0:12})"
    fi
  else
    fail "massdns not found in PATH"
  fi

  if [[ -s "$VPS_HUNT_PREFIX/config/resolvers.txt" ]]; then
    got_sha="$(sha256sum "$VPS_HUNT_PREFIX/config/resolvers.txt" | awk '{print $1}')"
    key="resolvers|${MASSDNS_REF}|${RESOLVERS_SHA256}"
    if [[ "$got_sha" != "$RESOLVERS_SHA256" ]]; then
      fail "resolvers.txt checksum mismatch (got $got_sha)"
    elif ! stamp_matches "resolvers" "$key" "$VPS_HUNT_PREFIX/config/resolvers.txt"; then
      warnv "resolvers.txt checksum ok but stamp does not match pin"
    else
      pass "resolvers file: $VPS_HUNT_PREFIX/config/resolvers.txt"
    fi
  else
    fail "resolvers file missing: $VPS_HUNT_PREFIX/config/resolvers.txt"
  fi

  gf_count="$(find "$VPS_HUNT_PREFIX/config/gf" -maxdepth 1 -name '*.json' 2>/dev/null | wc -l || true)"
  if (( gf_count > 0 )); then
    key="gf|${GF_REF}"
    if stamp_matches "gf-patterns" "$key"; then
      pass "gf patterns: $gf_count files"
    else
      warnv "gf patterns present but stamp does not match pin (${GF_REF:0:12})"
    fi
  else
    fail "gf patterns missing under $VPS_HUNT_PREFIX/config/gf"
  fi

  seclists_dir="$VPS_HUNT_PREFIX/wordlists/SecLists"
  if [[ -d "$seclists_dir/Discovery/Web-Content" && -d "$seclists_dir/Discovery/DNS" \
        && -d "$seclists_dir/Fuzzing" && -d "$seclists_dir/Passwords/Common-Credentials" ]]; then
    got="$(git_secure -c safe.directory="$seclists_dir" -C "$seclists_dir" rev-parse HEAD 2>/dev/null || true)"
    key="seclists|${SECLISTS_TAG}|${SECLISTS_REF}"
    if [[ "$got" != "$SECLISTS_REF" ]]; then
      fail "SecLists commit ${got:0:12} does not match pin ${SECLISTS_REF:0:12}"
    elif ! stamp_matches "SecLists" "$key"; then
      warnv "SecLists present at pinned commit but stamp does not match pin"
    else
      pass "SecLists ${SECLISTS_TAG} at pinned commit"
    fi
  else
    fail "SecLists not installed at $seclists_dir"
  fi

  assetnote_dir="$VPS_HUNT_PREFIX/wordlists/Assetnote"
  while IFS=$'\t' read -r assetnote_url assetnote_sha; do
    assetnote_count=$((assetnote_count + 1))
    assetnote_file="$assetnote_dir/${assetnote_url##*/}"
    if [[ ! -f "$assetnote_file" || -L "$assetnote_file" || ! -s "$assetnote_file" ]]; then
      fail "Assetnote wordlist missing: $assetnote_file"
      assetnote_bad=$((assetnote_bad + 1))
      continue
    fi
    got_sha="$(sha256sum "$assetnote_file" | awk '{print $1}')"
    if [[ "$got_sha" != "$assetnote_sha" ]]; then
      fail "Assetnote wordlist checksum mismatch: $assetnote_file (got $got_sha)"
      assetnote_bad=$((assetnote_bad + 1))
    fi
  done < <(assetnote_entries)
  if (( assetnote_count != 3 )); then
    fail "Assetnote wordlist configuration is incomplete"
  elif (( assetnote_bad == 0 )); then
    key="$(assetnote_stamp_key)"
    if stamp_matches "assetnote-wordlists" "$key"; then
      pass "Assetnote wordlists ${ASSETNOTE_TAG}: $assetnote_count files"
    else
      warnv "Assetnote wordlists checksum-verified but stamp does not match pin (${ASSETNOTE_TAG})"
    fi
  fi

  tpl_dir="$VPS_HUNT_PREFIX/nuclei-templates"
  tpl_found="$(find "$tpl_dir" -type f \( -name '*.yaml' -o -name '*.yml' \) -print -quit 2>/dev/null || true)"
  if [[ -n "$tpl_found" ]]; then
    key="nuclei-templates|${NUCLEI_TEMPLATES_TAG}|${NUCLEI_TEMPLATES_SHA256}"
    if stamp_matches "nuclei-templates" "$key"; then
      pass "nuclei templates present: $tpl_dir (${NUCLEI_TEMPLATES_TAG})"
    else
      warnv "nuclei templates present but stamp does not match pin (${NUCLEI_TEMPLATES_TAG})"
    fi
  else
    fail "nuclei templates missing: $tpl_dir"
  fi

  if [[ -x "$VPS_HUNT_PREFIX/bin/nuclei" ]]; then
    pass "nuclei engine binary present"
  else
    fail "nuclei engine binary missing: $VPS_HUNT_PREFIX/bin/nuclei"
  fi

  if [[ -L "$HUNTER_HOME" ]]; then
    fail "runtime home is a symlink: $HUNTER_HOME"
  elif [[ -d "$HUNTER_HOME" && -r "$HUNTER_HOME" && -x "$HUNTER_HOME" ]]; then
    if [[ -L "$HUNTER_HOME/.gf" && "$(readlink "$HUNTER_HOME/.gf")" == "$VPS_HUNT_PREFIX/config/gf" ]]; then
      pass "hunter gf link: $HUNTER_HOME/.gf"
    else
      fail "hunter gf link missing or wrong: $HUNTER_HOME/.gf"
    fi
    if [[ -L "$HUNTER_HOME/nuclei-templates" && "$(readlink "$HUNTER_HOME/nuclei-templates")" == "$tpl_dir" ]]; then
      pass "hunter nuclei templates link: $HUNTER_HOME/nuclei-templates"
    else
      fail "hunter nuclei templates link missing or wrong: $HUNTER_HOME/nuclei-templates"
    fi
  else
    warnv "cannot inspect $HUNTER_HOME (run verification as '$HUNTER_USER' to check config links)"
  fi
}

log "checking apt packages"
check_packages
log "checking runtime user"
check_hunter
log "checking Go toolchain"
check_go
log "checking tools"
check_tools
log "checking wordlists and config"
check_extras

printf '\nSummary: PASS=%d FAIL=%d WARN=%d\n' "$PASS_COUNT" "$FAIL_COUNT" "$WARN_COUNT"
if (( FAIL_COUNT > 0 )); then
  die "Verification failed with $FAIL_COUNT failure(s)."
fi
log "verification passed"
