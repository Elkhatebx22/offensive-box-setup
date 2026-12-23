#!/usr/bin/env bash
# =============================================================================
#  lib/vps/stamps.sh — checksum verification, install stamps, and stamp keys
#  shared by tools and data stages (sourced by lib/vps/common.sh).
# =============================================================================
# shellcheck shell=bash

verify_sha256() {
  local file="$1" expected="$2" actual
  actual="$(sha256sum "$file" | awk '{print $1}')"
  if [[ "$actual" != "$expected" ]]; then
    die "sha256 mismatch for $file (expected $expected, got $actual)"
  fi
  log "sha256 ok: $(basename "$file")"
}

stamp_matches() {
  local name="$1" key="$2" artifact="${3:-}" stored actual
  [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "invalid stamp name: $name"
  [[ -f "$STAMP_DIR/$name" && ! -L "$STAMP_DIR/$name" ]] || return 1
  stored="$(sed -n '1p' "$STAMP_DIR/$name" 2>/dev/null || true)"
  [[ "$stored" == "$key" ]] || return 1
  if [[ -n "$artifact" ]]; then
    [[ -f "$artifact" ]] || return 1
    stored="$(sed -n 's/^sha256 //p' "$STAMP_DIR/$name" 2>/dev/null | head -n 1 || true)"
    [[ -n "$stored" ]] || return 1
    actual="$(sha256sum "$artifact" | awk '{print $1}')"
    [[ "$stored" == "$actual" ]] || return 1
  fi
  return 0
}

write_stamp() {
  local name="$1" key="$2" artifact="${3:-}" tmp
  (( DRY_RUN )) && return 0
  [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "invalid stamp name: $name"
  [[ -L "$STAMP_DIR" ]] && die "refusing symlinked stamp directory: $STAMP_DIR"
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    install -d -m 0755 -o root -g root "${STAMP_DIR%/*}" "$STAMP_DIR"
  else
    mkdir -p "$STAMP_DIR"
  fi
  tmp="$(mktemp "$STAMP_DIR/.${name}.XXXXXX")"
  {
    printf '%s\n' "$key"
    if [[ -n "$artifact" ]]; then
      printf 'sha256 %s\n' "$(sha256sum "$artifact" | awk '{print $1}')"
    fi
  } > "$tmp"
  chmod 0644 "$tmp"
  mv -f "$tmp" "$STAMP_DIR/$name"
}

assetnote_entries() {
  printf '%s\t%s\n' \
    "$ASSETNOTE_APIROUTES_URL" "$ASSETNOTE_APIROUTES_SHA256" \
    "$ASSETNOTE_PARAMS_URL" "$ASSETNOTE_PARAMS_SHA256" \
    "$ASSETNOTE_PHP_URL" "$ASSETNOTE_PHP_SHA256"
}

assetnote_stamp_key() {
  printf 'assetnote|%s|%s|%s|%s|%s|%s|%s' \
    "$ASSETNOTE_TAG" \
    "$ASSETNOTE_APIROUTES_URL" "$ASSETNOTE_APIROUTES_SHA256" \
    "$ASSETNOTE_PARAMS_URL" "$ASSETNOTE_PARAMS_SHA256" \
    "$ASSETNOTE_PHP_URL" "$ASSETNOTE_PHP_SHA256"
}

tool_stamp_key() {
  local type="$1" source="$2" version="$3" name="$4" entry="${5:-}" deps="${6:-}" workdir="${7:-}"
  case "$type" in
    go)
      printf 'go|%s@%s' "$source" "$version"
      if [[ "$name" == "nuclei" ]]; then
        printf '|wrapper:1'
      fi
      ;;
    pipx)
      printf 'pipx|%s==%s|lock:%s' "$source" "$version" "$(file_sha256 "$PY_LOCK_DIR/$name.txt")"
      ;;
    gem)
      printf 'gem|%s@%s|lock:%s' "$source" "$version" "$(file_sha256 "$RB_LOCK_DIR/$name.txt")"
      ;;
    gitpy)
      printf 'gitpy|%s@%s|entry:%s|deps:%s|workdir:%s|lock:%s' \
        "$source" "$version" "$entry" "$deps" "$workdir" "$(file_sha256 "$PY_LOCK_DIR/$name.txt")"
      ;;
    *)
      die "unknown tool type for stamp key: $type"
      ;;
  esac
}
