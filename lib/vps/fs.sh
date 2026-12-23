#!/usr/bin/env bash
# =============================================================================
#  lib/vps/fs.sh — temp tracking, path validation, atomic installs, and
#  hunter-owned runtime directories (sourced by lib/vps/common.sh).
# =============================================================================
# shellcheck shell=bash

TEMP_PATHS=()

cleanup_temps() {
  local path
  for path in "${TEMP_PATHS[@]:-}"; do
    if [[ -n "$path" && ( -e "$path" || -L "$path" ) ]]; then
      rm -rf -- "$path" 2>/dev/null || true
    fi
  done
  TEMP_PATHS=()
}

register_temp_path() {
  TEMP_PATHS+=("${1:?temp path required}")
}

make_temp_dir() {
  local prefix="${1:-tmp}"
  [[ "$prefix" =~ ^[a-z0-9-]+$ ]] || die "invalid temp prefix: $prefix"
  TMP_PATH="$(mktemp -d "$TMPDIR/vps-hunting-${prefix}.XXXXXX")" || die "mktemp failed"
  register_temp_path "$TMP_PATH"
}

make_temp_file() {
  local prefix="${1:-tmp}"
  [[ "$prefix" =~ ^[a-z0-9-]+$ ]] || die "invalid temp prefix: $prefix"
  TMP_PATH="$(mktemp "$TMPDIR/vps-hunting-${prefix}.XXXXXX")" || die "mktemp failed"
  register_temp_path "$TMP_PATH"
}

validate_install_path() {
  local name="$1" value="$2"
  [[ "$value" == /* ]] || die "$name must be an absolute path: $value"
  [[ "$value" != *$'\n'* && "$value" != *$'\r'* ]] || die "$name contains control characters"
  case "/$value/" in
    *"/../"*|*"/./"*) die "$name contains unsafe path segments: $value" ;;
  esac
}

file_sha256() {
  local file="$1"
  [[ -f "$file" && ! -L "$file" ]] || die "refusing missing or symlinked file: $file"
  sha256sum "$file" | awk '{print $1}'
}

ensure_hunter_home() {
  (( DRY_RUN )) && return 0
  [[ -L "$HUNTER_HOME" ]] && die "refusing symlinked runtime home: $HUNTER_HOME"
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    id -u "$HUNTER_USER" >/dev/null 2>&1 || die "runtime user '$HUNTER_USER' not found; run the bootstrap stage first"
    install -d -m 0750 -o "$HUNTER_USER" -g "$HUNTER_GROUP" "$HUNTER_HOME"
  else
    mkdir -p "$HUNTER_HOME"
  fi
}

link_hunter_path() {
  local target="$1" link="$2"
  if (( DRY_RUN )); then
    log "[dry-run] link $link -> $target"
    return 0
  fi
  ensure_hunter_home
  if [[ -L "$link" && "$(readlink "$link")" == "$target" ]]; then
    log "[skip] $link already links to $target"
    return 0
  fi
  if [[ -e "$link" || -L "$link" ]]; then
    warn "$link already exists; leaving it unchanged (target: $target)"
    return 0
  fi
  run_as_hunter ln -s "$target" "$link"
}

ensure_build_dirs() {
  (( DRY_RUN )) && return 0
  [[ -d "$BIN_DIR" && ! -L "$BIN_DIR" ]] || die "binary directory missing or is a symlink: $BIN_DIR"
  local -a root_dirs=(
    "/var/lib/vps-hunting" "$STAMP_DIR" "$LOCK_STAGE_DIR"
    "$BUILD_DIR" "$BUILD_DIR/src"
    "$VPS_HUNT_PREFIX" "$VPS_HUNT_PREFIX/tools" "$VPS_HUNT_PREFIX/bin"
    "$VPS_HUNT_PREFIX/config" "$VPS_HUNT_PREFIX/wordlists"
    "$VPS_HUNT_PREFIX/nuclei-templates" "$VPS_HUNT_PREFIX/venvs"
    "$PIPX_HOME" "$PIPX_HOME/venvs"
    "$GEM_HOME_DIR" "$GEM_BIN_DIR"
  )
  local -a hunter_dirs=(
    "$HUNTER_GOCACHE" "$HUNTER_GOMODCACHE" "$HUNTER_GOPATH" "$GO_STAGE_BIN"
    "$HUNTER_TMP"
  )
  local path
  for path in "${root_dirs[@]}" "${hunter_dirs[@]}"; do
    [[ -L "$path" ]] && die "refusing symlinked runtime directory: $path"
  done
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    id -u "$HUNTER_USER" >/dev/null 2>&1 || die "runtime user '$HUNTER_USER' not found; run the bootstrap stage first"
    local root_only=("/var/lib/vps-hunting" "$STAMP_DIR" "$LOCK_STAGE_DIR" "$BUILD_DIR" "$BUILD_DIR/src" "$VPS_HUNT_PREFIX" "$PIPX_HOME")
    local shared=("$VPS_HUNT_PREFIX/tools" "$VPS_HUNT_PREFIX/bin" "$VPS_HUNT_PREFIX/config" \
      "$VPS_HUNT_PREFIX/wordlists" "$VPS_HUNT_PREFIX/nuclei-templates" "$VPS_HUNT_PREFIX/venvs" \
      "$PIPX_HOME/venvs" "$GEM_HOME_DIR" "$GEM_BIN_DIR")
    local go_dirs=("$HUNTER_GOCACHE" "$HUNTER_GOMODCACHE" "$HUNTER_GOPATH" "$GO_STAGE_BIN")
    install -d -m 0755 -o root -g root "${root_only[@]}"
    chown root:root "${root_only[@]}"
    chmod 0755 "${root_only[@]}"
    install -d -m 0755 -o root -g "$HUNTER_GROUP" "${shared[@]}"
    chown "root:$HUNTER_GROUP" "${shared[@]}"
    chmod 0755 "${shared[@]}"
    install -d -m 0750 -o "$HUNTER_USER" -g "$HUNTER_GROUP" "${go_dirs[@]}"
    chown "$HUNTER_USER:$HUNTER_GROUP" "${go_dirs[@]}"
    chmod 0750 "${go_dirs[@]}"
    install -d -m 0700 -o "$HUNTER_USER" -g "$HUNTER_GROUP" "$HUNTER_TMP"
    chown "$HUNTER_USER:$HUNTER_GROUP" "$HUNTER_TMP"
    chmod 0700 "$HUNTER_TMP"
  else
    mkdir -p "${root_dirs[@]}" "${hunter_dirs[@]}"
  fi
}

make_hunter_dir() {
  local path="$1" mode="${2:-0755}"
  (( DRY_RUN )) && return 0
  [[ -L "$path" ]] && die "refusing symlinked directory: $path"
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    install -d -m "$mode" -o "$HUNTER_USER" -g "$HUNTER_GROUP" "$path"
    chown "$HUNTER_USER:$HUNTER_GROUP" "$path"
    chmod "$mode" "$path"
  else
    mkdir -p "$path"
  fi
}

reset_hunter_dir() {
  local path="$1" mode="${2:-0755}"
  (( DRY_RUN )) && return 0
  [[ -L "$path" ]] && die "refusing symlinked directory: $path"
  rm -rf -- "$path"
  make_hunter_dir "$path" "$mode"
}

install_file_atomic() {
  local src="$1" dest="$2" mode="${3:-0644}" owner="${4:-root}" group="${5:-root}" tmp parent base
  [[ -f "$src" && ! -L "$src" ]] || die "install source missing or is a symlink: $src"
  parent="$(dirname "$dest")"
  base="$(basename "$dest")"
  [[ -d "$parent" && ! -L "$parent" ]] || die "install destination directory missing or symlinked: $parent"
  tmp="$(mktemp "$parent/.${base}.XXXXXX")" || die "mktemp failed for $dest"
  rm -f -- "$tmp"
  # Copy without dereferencing the source so a symlink swap cannot make root read an arbitrary file.
  if ! cp --no-dereference -- "$src" "$tmp"; then
    rm -f -- "$tmp"
    die "failed to stage $dest"
  fi
  if [[ ! -f "$tmp" || -L "$tmp" ]]; then
    rm -f -- "$tmp"
    die "refusing non-regular install source: $src"
  fi
  chmod "$mode" "$tmp" || { rm -f -- "$tmp"; die "failed to chmod $dest"; }
  chown "$owner:$group" "$tmp" || { rm -f -- "$tmp"; die "failed to chown $dest"; }
  mv -f -- "$tmp" "$dest"
}

install_binary_atomic() {
  local src="$1" dest="$2" mode="${3:-0755}"
  install_file_atomic "$src" "$dest" "$mode" root root
}

make_hunter_readable() {
  local path="$1"
  [[ -e "$path" || -L "$path" ]] || return 0
  [[ -L "$path" ]] && die "refusing symlinked runtime artifact: $path"
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    id -u "$HUNTER_USER" >/dev/null 2>&1 || die "runtime user '$HUNTER_USER' not found; run the bootstrap stage first"
    chown -R "root:$HUNTER_GROUP" "$path"
  fi
  chmod -R a+rX,go-w "$path"
}

stage_lock_file() {
  local src="$1" dest="$2" tmp src_sha dest_sha
  [[ -f "$src" && ! -L "$src" ]] || die "lock file not found: $src"
  [[ -L "$LOCK_STAGE_DIR" ]] && die "refusing symlinked lock staging directory: $LOCK_STAGE_DIR"
  [[ -L "$dest" ]] && die "refusing symlinked staged lock file: $dest"
  install -d -m 0755 -o root -g root "$LOCK_STAGE_DIR"
  chown root:root "$LOCK_STAGE_DIR"
  chmod 0755 "$LOCK_STAGE_DIR"
  src_sha="$(file_sha256 "$src")"
  tmp="$(mktemp "$LOCK_STAGE_DIR/.lock.XXXXXX")" || die "mktemp failed for lock staging"
  rm -f -- "$tmp"
  if ! cp --no-dereference -- "$src" "$tmp"; then
    rm -f -- "$tmp"
    die "failed to stage lock file: $src"
  fi
  if [[ ! -f "$tmp" || -L "$tmp" ]]; then
    rm -f -- "$tmp"
    die "refusing non-regular lock source: $src"
  fi
  dest_sha="$(sha256sum "$tmp" | awk '{print $1}')"
  if [[ "$dest_sha" != "$src_sha" ]]; then
    rm -f -- "$tmp"
    die "staged lock checksum mismatch for $src"
  fi
  chmod 0644 "$tmp" || { rm -f -- "$tmp"; die "failed to chmod staged lock file: $src"; }
  chown root:root "$tmp" || { rm -f -- "$tmp"; die "failed to chown staged lock file: $src"; }
  mv -f -- "$tmp" "$dest"
  if [[ "$(sha256sum "$dest" | awk '{print $1}')" != "$src_sha" ]]; then
    die "staged lock file changed unexpectedly: $dest"
  fi
}
