#!/usr/bin/env bash
# =============================================================================
#  lib/vps/manifest.sh — VPS manifest parsing, hash-lock validation, and
#  pinned variable loading (sourced by lib/vps/common.sh).
# =============================================================================
# shellcheck shell=bash

validate_python_lock() {
  local file="$1" expect_name="${2:-}" expect_version="${3:-}"
  local line trimmed idx=0 pkg_lines=0 found_expect=0 pkg_key
  local pending_pkg="" pending_hashes=0
  local -A seen_pkgs=()
  local pkg_re='^([A-Za-z0-9][A-Za-z0-9._-]*)==([A-Za-z0-9][A-Za-z0-9._+!-]*)[[:space:]]*\\?$'
  local hash_re='^--hash=sha256:[0-9a-f]{64}[[:space:]]*\\?$'
  [[ -f "$file" && ! -L "$file" ]] || die "missing Python lock file: $file"
  while IFS= read -r line || [[ -n "$line" ]]; do
    idx=$((idx + 1))
    [[ "$line" != *$'\r'* ]] || die "$file:$idx contains CR characters"
    trimmed="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$trimmed" || "$trimmed" == \#* ]] && continue
    if [[ "$trimmed" =~ $hash_re ]]; then
      [[ -n "$pending_pkg" ]] || die "Python lock file $file:$idx has a hash without a package"
      pending_hashes=$((pending_hashes + 1))
      continue
    fi
    if [[ "$trimmed" =~ $pkg_re ]]; then
      if [[ -n "$pending_pkg" ]] && (( pending_hashes == 0 )); then
        die "Python lock file $file: package $pending_pkg has no hashes"
      fi
      local pkg_name="${BASH_REMATCH[1]}"
      local pkg_version="${BASH_REMATCH[2]}"
      pkg_key="${pkg_name,,}"
      [[ -z "${seen_pkgs[$pkg_key]:-}" ]] || die "Python lock file $file:$idx duplicate package: $pkg_name"
      seen_pkgs[$pkg_key]=1
      pending_pkg="${pkg_name}==${pkg_version}"
      pending_hashes=0
      pkg_lines=$((pkg_lines + 1))
      if [[ -n "$expect_name" && "$pkg_key" == "${expect_name,,}" &&
            "$pkg_version" == "$expect_version" ]]; then
        found_expect=1
      fi
      continue
    fi
    die "unsupported line in Python lock file $file:$idx"
  done < "$file"
  if [[ -n "$pending_pkg" ]] && (( pending_hashes == 0 )); then
    die "Python lock file $file: package $pending_pkg has no hashes"
  fi
  if [[ -n "$expect_name" ]] && (( ! found_expect )); then
    die "Python lock file $file does not pin ${expect_name}==${expect_version}"
  fi
}

validate_gem_lock() {
  local file="$1" expect_name="${2:-}" expect_version="${3:-}"
  local line gname gver gsha extra idx=0 pkg_lines=0 found_expect=0
  local -A seen_gems=()
  [[ -f "$file" && ! -L "$file" ]] || die "missing Ruby gem lock file: $file"
  while IFS= read -r line || [[ -n "$line" ]]; do
    idx=$((idx + 1))
    [[ "$line" != *$'\r'* ]] || die "$file:$idx contains CR characters"
    [[ -z "$line" || "$line" == \#* ]] && continue
    read -r gname gver gsha extra <<< "$line"
    [[ "$gname" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "$file:$idx invalid gem name: $gname"
    [[ "$gver" =~ ^[0-9][0-9A-Za-z._-]*$ ]] || die "$file:$idx invalid gem version: $gver"
    [[ "$gsha" =~ ^[0-9a-f]{64}$ ]] || die "$file:$idx invalid gem sha256: $gsha"
    [[ -z "$extra" ]] || die "$file:$idx has unexpected fields"
    [[ -z "${seen_gems[$gname]:-}" ]] || die "$file:$idx duplicate gem name: $gname"
    seen_gems[$gname]=1
    pkg_lines=$((pkg_lines + 1))
    if [[ -n "$expect_name" && "$gname" == "$expect_name" && "$gver" == "$expect_version" ]]; then
      found_expect=1
    fi
  done < "$file"
  (( pkg_lines > 0 )) || die "Ruby gem lock file has no entries: $file"
  if [[ -n "$expect_name" ]] && (( ! found_expect )); then
    die "Ruby gem lock file $file does not pin ${expect_name} ${expect_version}"
  fi
}

manifest_lines() {
  local file="${1:-$PACKAGES_FILE}"
  [[ -f "$file" && ! -L "$file" && -r "$file" ]] || die "manifest file not found: $file"
  awk '!/^```/ { print }' "$file"
}

validate_packages_file() {
  local line idx=0 name type version source entry deps stage workdir verify_cmd
  local -A seen=()
  local -a fields
  local verify_re="^[A-Za-z0-9 _./:@%+=,|&;()'\"<>-]+$"
  while IFS= read -r line || [[ -n "$line" ]]; do
    idx=$((idx + 1))
    [[ -z "$line" || "$line" == \#* ]] && continue
    [[ "$line" != *$'\r'* ]] || die "$PACKAGES_FILE:$idx contains CR characters"
    if [[ "$line" == *$'\t'* ]]; then
      fields=()
      IFS=$'\t' read -r -a fields <<< "$line"
      (( ${#fields[@]} == 9 )) || die "$PACKAGES_FILE:$idx expected 9 tab-separated fields"
      name="${fields[0]}"
      type="${fields[1]}"
      version="${fields[2]}"
      source="${fields[3]}"
      entry="${fields[4]}"
      deps="${fields[5]}"
      stage="${fields[6]}"
      workdir="${fields[7]}"
      verify_cmd="${fields[8]}"
      [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "$PACKAGES_FILE:$idx invalid tool name: $name"
      [[ "$name" != "." && "$name" != ".." ]] || die "$PACKAGES_FILE:$idx invalid tool name: $name"
      [[ -z "${seen[$name]:-}" ]] || die "$PACKAGES_FILE:$idx duplicate tool name: $name"
      seen[$name]=1
      case "$type" in
        go)
          [[ "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z._-]+)?$ ]] || die "$PACKAGES_FILE:$idx invalid go version for $name: $version"
          [[ "$source" =~ ^github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$ ]] || die "$PACKAGES_FILE:$idx invalid go module path for $name: $source"
          [[ "$entry" == "-" && "$deps" == "-" && "$workdir" == "-" ]] || die "$PACKAGES_FILE:$idx go row has unexpected entry/deps/workdir: $name"
          ;;
        pipx)
          [[ "$source" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "$PACKAGES_FILE:$idx invalid pipx package for $name: $source"
          [[ "$version" =~ ^[A-Za-z0-9][A-Za-z0-9._!+-]*$ ]] || die "$PACKAGES_FILE:$idx invalid pipx version for $name: $version"
          [[ "$entry" == "-" && "$deps" == "-" && "$workdir" == "-" ]] || die "$PACKAGES_FILE:$idx pipx row has unexpected entry/deps/workdir: $name"
          validate_python_lock "$PY_LOCK_DIR/$name.txt" "$source" "$version"
          ;;
        gem)
          [[ "$source" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "$PACKAGES_FILE:$idx invalid gem name for $name: $source"
          [[ "$version" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "$PACKAGES_FILE:$idx invalid gem version for $name: $version"
          [[ "$entry" == "-" && "$deps" == "-" && "$workdir" == "-" ]] || die "$PACKAGES_FILE:$idx gem row has unexpected entry/deps/workdir: $name"
          validate_gem_lock "$RB_LOCK_DIR/$name.txt" "$source" "$version"
          ;;
        gitpy)
          [[ "$source" =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\.git$ ]] || die "$PACKAGES_FILE:$idx invalid git URL for $name: $source"
          [[ "$version" =~ ^[0-9a-f]{40}$ ]] || die "$PACKAGES_FILE:$idx invalid git commit for $name: $version"
          [[ "$entry" == "." || "$entry" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || die "$PACKAGES_FILE:$idx invalid entry for $name: $entry"
          [[ "$entry" != *".."* ]] || die "$PACKAGES_FILE:$idx unsafe entry for $name: $entry"
          [[ "$deps" == "-" || "$deps" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*( [A-Za-z0-9][A-Za-z0-9._+-]*)*$ ]] || die "$PACKAGES_FILE:$idx invalid deps for $name: $deps"
          [[ "$workdir" == "-" || "$workdir" == "tool" ]] || die "$PACKAGES_FILE:$idx invalid workdir for $name: $workdir"
          validate_python_lock "$PY_LOCK_DIR/$name.txt"
          ;;
        *)
          die "$PACKAGES_FILE:$idx unknown tool type '$type' for $name"
          ;;
      esac
      [[ "$stage" =~ ^(recon|http|fuzz|vuln|python)$ ]] || die "$PACKAGES_FILE:$idx invalid stage for $name: $stage"
      [[ -n "$verify_cmd" ]] || die "$PACKAGES_FILE:$idx empty verify command for $name"
      [[ "$verify_cmd" =~ $verify_re ]] || die "$PACKAGES_FILE:$idx unsafe verify command for $name"
    elif [[ "$line" =~ ^[A-Z][A-Z0-9_]*= ]]; then
      continue
    else
      [[ "$line" =~ ^[a-z0-9][a-z0-9+.-]*$ ]] || die "$PACKAGES_FILE:$idx invalid apt package name: $line"
    fi
  done < <(manifest_lines)
}

load_packages_vars() {
  local line key val req
  local url_re='^https://[A-Za-z0-9._~:/?#@!$&()*+,;=%-]+$'
  local -A seen_vars=()
  [[ -f "$PACKAGES_FILE" && ! -L "$PACKAGES_FILE" && -r "$PACKAGES_FILE" ]] || die "manifest file not found: $PACKAGES_FILE"
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]] || continue
    key="${BASH_REMATCH[1]}"
    val="${BASH_REMATCH[2]}"
    [[ -z "${seen_vars[$key]:-}" ]] || die "duplicate variable '$key' in $PACKAGES_FILE"
    seen_vars[$key]=1
    val="${val#\"}"
    val="${val%\"}"
    val="${val#\'}"
    val="${val%\'}"
    case "$key" in
      GO_VERSION)
        [[ "$val" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || die "invalid GO_VERSION: $val"
        ;;
      GO_SHA256_AMD64|GO_SHA256_ARM64|RESOLVERS_SHA256|NUCLEI_TEMPLATES_SHA256|\
      ASSETNOTE_APIROUTES_SHA256|ASSETNOTE_PARAMS_SHA256|ASSETNOTE_PHP_SHA256)
        [[ "$val" =~ ^[0-9a-f]{64}$ ]] || die "invalid sha256 for $key: $val"
        ;;
      MASSDNS_URL|GF_URL|SECLISTS_URL|\
      ASSETNOTE_APIROUTES_URL|ASSETNOTE_PARAMS_URL|ASSETNOTE_PHP_URL)
        [[ "$val" =~ $url_re ]] || die "invalid URL for $key: $val"
        ;;
      MASSDNS_REF|GF_REF|SECLISTS_REF)
        [[ "$val" =~ ^[0-9a-f]{40}$ ]] || die "invalid git commit for $key: $val"
        ;;
      SECLISTS_TAG|NUCLEI_TEMPLATES_TAG|ASSETNOTE_TAG)
        [[ "$val" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "invalid tag for $key: $val"
        ;;
      *)
        die "unrecognized variable '$key' in $PACKAGES_FILE"
        ;;
    esac
    declare -gx "$key=$val"
  done < <(manifest_lines)
  for req in GO_VERSION GO_SHA256_AMD64 GO_SHA256_ARM64 \
    MASSDNS_URL MASSDNS_REF RESOLVERS_SHA256 \
    GF_URL GF_REF SECLISTS_URL SECLISTS_TAG SECLISTS_REF \
    NUCLEI_TEMPLATES_TAG NUCLEI_TEMPLATES_SHA256 \
    ASSETNOTE_TAG ASSETNOTE_APIROUTES_URL ASSETNOTE_APIROUTES_SHA256 \
    ASSETNOTE_PARAMS_URL ASSETNOTE_PARAMS_SHA256 \
    ASSETNOTE_PHP_URL ASSETNOTE_PHP_SHA256; do
    [[ -n "${!req:-}" ]] || die "missing required variable '$req' in $PACKAGES_FILE"
  done
  validate_python_lock "$BUILD_LOCK"
  grep -qE '^setuptools==' "$BUILD_LOCK" || die "build lock is missing setuptools: $BUILD_LOCK"
  grep -qE '^wheel==' "$BUILD_LOCK" || die "build lock is missing wheel: $BUILD_LOCK"
  validate_packages_file
}

list_apt_packages() {
  manifest_lines | awk -F'\t' '!/^[[:space:]]*(#|$)/ && NF == 1 && $1 !~ /=/'
}
