#!/usr/bin/env bash
# 60-wordlists.sh — SecLists, Assetnote subset, gf patterns, resolvers and nuclei templates.
set -Eeuo pipefail

_src="${BASH_SOURCE[0]}"
if [[ "$_src" == */* ]]; then _dir="${_src%/*}"; else _dir="."; fi
SCRIPT_DIR="$(cd "$_dir/../.." && pwd)"
# shellcheck source=../../lib/vps/common.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/vps/common.sh"

need_root
init_logging "wordlists"
ensure_build_dirs

remove_legacy_root_link() {
  local link="$1" expected="$2"
  if [[ -L "$link" ]] && [[ "$(readlink "$link" 2>/dev/null || true)" == "$expected" ]]; then
    if (( DRY_RUN )); then
      log "[dry-run] remove legacy root link $link"
      return 0
    fi
    run_cmd rm -f -- "$link"
    log "removed legacy root link $link"
  elif [[ -e "$link" || -L "$link" ]]; then
    warn "not touching unexpected path $link (expected managed symlink to $expected)"
  fi
}

install_seclists() {
  local name="SecLists" key="seclists|${SECLISTS_TAG}|${SECLISTS_REF}"
  local dest="$VPS_HUNT_PREFIX/wordlists/SecLists"
  local stage got
  if (( ! FORCE )) && stamp_matches "$name" "$key" && [[ -d "$dest/Discovery/Web-Content" ]]; then
    got="$(git_secure -C "$dest" rev-parse HEAD 2>/dev/null || true)"
    if [[ "$got" == "$SECLISTS_REF" ]]; then
      log "[skip] SecLists ${SECLISTS_TAG} already installed"
      SKIPPED=$((SKIPPED + 1))
      return 0
    fi
  fi
  if (( DRY_RUN )); then
    log "[dry-run] sparse clone SecLists ${SECLISTS_TAG} (${SECLISTS_REF:0:12}) -> $dest"
    INSTALLED=$((INSTALLED + 1))
    return 0
  fi
  stage="$(mktemp -d "$(dirname "$dest")/.SecLists.XXXXXX")" || die "mktemp failed"
  register_temp_path "$stage"
  run_cmd git_secure clone -q --depth 1 --filter=blob:none --sparse \
    --branch "$SECLISTS_TAG" "$SECLISTS_URL" "$stage"
  run_cmd git_secure -C "$stage" sparse-checkout set \
    Discovery/Web-Content Discovery/DNS Fuzzing Passwords/Common-Credentials
  got="$(git_secure -C "$stage" rev-parse HEAD)"
  if [[ "$got" != "$SECLISTS_REF" ]]; then
    die "SecLists tag ${SECLISTS_TAG} resolved to $got, expected $SECLISTS_REF (tag moved?)"
  fi
  for dir in Discovery/Web-Content Discovery/DNS Fuzzing Passwords/Common-Credentials; do
    [[ -d "$stage/$dir" ]] || die "SecLists sparse checkout is missing $dir"
  done
  rm -rf -- "$dest"
  mv "$stage" "$dest"
  make_hunter_readable "$dest"
  write_stamp "$name" "$key"
  log "[ok] installed SecLists ${SECLISTS_TAG} -> $dest"
  INSTALLED=$((INSTALLED + 1))
}

install_assetnote_wordlists() {
  local name="assetnote-wordlists" dest="$VPS_HUNT_PREFIX/wordlists/Assetnote"
  local key url sha file stage all_ok=1 i
  local -a urls=() shas=()
  key="$(assetnote_stamp_key)"
  while IFS=$'\t' read -r url sha; do
    urls+=("$url")
    shas+=("$sha")
  done < <(assetnote_entries)
  (( ${#urls[@]} == 3 && ${#shas[@]} == 3 )) || die "invalid Assetnote wordlist configuration"
  if (( ! FORCE )) && stamp_matches "$name" "$key"; then
    for i in "${!urls[@]}"; do
      file="$dest/${urls[$i]##*/}"
      if [[ ! -f "$file" || -L "$file" || ! -s "$file" ]] \
        || [[ "$(sha256sum "$file" | awk '{print $1}')" != "${shas[$i]}" ]]; then
        all_ok=0
        break
      fi
    done
    if (( all_ok )); then
      log "[skip] Assetnote wordlists ${ASSETNOTE_TAG} already installed"
      SKIPPED=$((SKIPPED + 1))
      return 0
    fi
  fi
  if (( DRY_RUN )); then
    for i in "${!urls[@]}"; do
      file="${urls[$i]##*/}"
      log "[dry-run] download $file verify sha256 ${shas[$i]:0:12} -> $dest/$file"
    done
    INSTALLED=$((INSTALLED + 1))
    return 0
  fi
  stage="$(mktemp -d "$(dirname "$dest")/.Assetnote.XXXXXX")" || die "mktemp failed"
  register_temp_path "$stage"
  for i in "${!urls[@]}"; do
    file="${urls[$i]##*/}"
    [[ "$file" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*\.txt$ ]] || die "unsafe Assetnote wordlist filename: $file"
    [[ ! -e "$stage/$file" && ! -L "$stage/$file" ]] || die "duplicate Assetnote wordlist filename: $file"
    curl_secure -o "$stage/$file" "${urls[$i]}"
    verify_sha256 "$stage/$file" "${shas[$i]}"
    [[ -s "$stage/$file" ]] || die "downloaded Assetnote wordlist is empty: $file"
  done
  rm -rf -- "$dest"
  mv "$stage" "$dest"
  make_hunter_readable "$dest"
  write_stamp "$name" "$key"
  log "[ok] installed Assetnote wordlists ${ASSETNOTE_TAG} -> $dest"
  INSTALLED=$((INSTALLED + 1))
}

install_gf_patterns() {
  local name="gf-patterns" key="gf|${GF_REF}"
  local src="$BUILD_DIR/src/gf" dest="$VPS_HUNT_PREFIX/config/gf"
  local stage count=0
  if (( ! FORCE )) && stamp_matches "$name" "$key" && compgen -G "$dest/*.json" >/dev/null; then
    log "[skip] gf patterns already installed"
    remove_legacy_root_link /root/.gf "$dest"
    link_hunter_path "$dest" "$HUNTER_HOME/.gf"
    SKIPPED=$((SKIPPED + 1))
    return 0
  fi
  if (( DRY_RUN )); then
    log "[dry-run] fetch gf patterns ${GF_REF:0:12} -> $dest and link $HUNTER_HOME/.gf"
    INSTALLED=$((INSTALLED + 1))
    return 0
  fi
  fetch_pinned "$GF_URL" "$GF_REF" "$src"
  [[ -d "$src/examples" ]] || die "gf source has no examples directory: $src"
  stage="$(mktemp -d "$(dirname "$dest")/.gf.XXXXXX")" || die "mktemp failed"
  register_temp_path "$stage"
  for file in "$src"/examples/*.json; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    cp -f -- "$file" "$stage/"
    count=$((count + 1))
  done
  (( count > 0 )) || die "gf source produced no JSON pattern files"
  rm -rf -- "$dest"
  mv "$stage" "$dest"
  make_hunter_readable "$dest"
  remove_legacy_root_link /root/.gf "$dest"
  link_hunter_path "$dest" "$HUNTER_HOME/.gf"
  write_stamp "$name" "$key"
  log "[ok] installed $count gf patterns -> $dest"
  INSTALLED=$((INSTALLED + 1))
}

install_resolvers() {
  local name="resolvers" key="resolvers|${MASSDNS_REF}|${RESOLVERS_SHA256}"
  local dest="$VPS_HUNT_PREFIX/config/resolvers.txt"
  local url="https://raw.githubusercontent.com/blechschmidt/massdns/${MASSDNS_REF}/lists/resolvers.txt"
  if (( ! FORCE )) && stamp_matches "$name" "$key" "$dest" && [[ -s "$dest" ]]; then
    log "[skip] resolvers.txt already installed"
    SKIPPED=$((SKIPPED + 1))
    return 0
  fi
  if (( DRY_RUN )); then
    log "[dry-run] download $url and verify sha256 $RESOLVERS_SHA256 -> $dest"
    INSTALLED=$((INSTALLED + 1))
    return 0
  fi
  make_temp_file resolvers
  curl_secure -o "$TMP_PATH" "$url"
  verify_sha256 "$TMP_PATH" "$RESOLVERS_SHA256"
  [[ -s "$TMP_PATH" ]] || die "downloaded resolvers.txt is empty"
  install_file_atomic "$TMP_PATH" "$dest" 0644 root "$HUNTER_GROUP"
  rm -f -- "$TMP_PATH"
  write_stamp "$name" "$key" "$dest"
  log "[ok] installed resolvers -> $dest"
  INSTALLED=$((INSTALLED + 1))
}

install_nuclei_templates() {
  local name="nuclei-templates" dest="$VPS_HUNT_PREFIX/nuclei-templates"
  local key="nuclei-templates|${NUCLEI_TEMPLATES_TAG}|${NUCLEI_TEMPLATES_SHA256}"
  local url="https://github.com/projectdiscovery/nuclei-templates/archive/refs/tags/${NUCLEI_TEMPLATES_TAG}.tar.gz"
  local stage found
  if (( ! FORCE )) && stamp_matches "$name" "$key" && [[ -d "$dest" ]] \
    && [[ -n "$(find "$dest" -type f \( -name '*.yaml' -o -name '*.yml' \) -print -quit 2>/dev/null || true)" ]]; then
    log "[skip] nuclei templates ${NUCLEI_TEMPLATES_TAG} already installed"
    remove_legacy_root_link /root/nuclei-templates "$dest"
    link_hunter_path "$dest" "$HUNTER_HOME/nuclei-templates"
    SKIPPED=$((SKIPPED + 1))
    return 0
  fi
  if (( DRY_RUN )); then
    log "[dry-run] download pinned nuclei templates $url, verify sha256 ${NUCLEI_TEMPLATES_SHA256:0:12}, extract -> $dest and link $HUNTER_HOME/nuclei-templates"
    INSTALLED=$((INSTALLED + 1))
    return 0
  fi
  make_temp_file tpl
  local archive="$TMP_PATH"
  curl_secure -o "$archive" "$url"
  verify_sha256 "$archive" "$NUCLEI_TEMPLATES_SHA256"
  stage="$(mktemp -d "$(dirname "$dest")/.nuclei-templates.XXXXXX")" || die "mktemp failed"
  register_temp_path "$stage"
  extract_tar_safe "$archive" "$stage" 1 0
  found="$(find "$stage" -type f \( -name '*.yaml' -o -name '*.yml' \) -print -quit 2>/dev/null || true)"
  [[ -n "$found" ]] || die "nuclei templates archive has no YAML files"
  rm -rf -- "$dest"
  mv "$stage" "$dest"
  make_hunter_readable "$dest"
  rm -f -- "$archive"
  remove_legacy_root_link /root/nuclei-templates "$dest"
  link_hunter_path "$dest" "$HUNTER_HOME/nuclei-templates"
  write_stamp "$name" "$key"
  log "[ok] installed nuclei templates ${NUCLEI_TEMPLATES_TAG} -> $dest"
  INSTALLED=$((INSTALLED + 1))
}

install_seclists
install_assetnote_wordlists
install_gf_patterns
install_resolvers
install_nuclei_templates
finish_stage
