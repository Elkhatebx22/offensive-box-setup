#!/usr/bin/env bash
# =============================================================================
#  lib/vps/snapshot.sh — root-owned verification snapshot for the VPS
#  installer. Copies the installer, all lib/vps modules, the verify stage,
#  manifest, and lock files to /var/lib/vps-hunting/installer so the
#  unprivileged hunter user can run --verify without trusting the checkout.
#  (sourced by lib/vps/common.sh).
# =============================================================================
# shellcheck shell=bash

VPS_SNAPSHOT_DIR="/var/lib/vps-hunting/installer"

snapshot_manifest_files() {
  # snapshot_manifest_files <source_dir> — print relative paths copied into
  # the verification snapshot, in deterministic order.
  local src="$1" file rel
  [[ -d "$src" && ! -L "$src" ]] || die "invalid snapshot source directory: $src"
  printf '%s\n' install-vps.sh manifests/vps-hunting-server.ini scripts/vps/90-verify.sh
  for file in "$src"/lib/vps/*.sh; do
    [[ -e "$file" || -L "$file" ]] || continue
    printf '%s\n' "lib/vps/${file##*/}"
  done
  for file in "$src"/locks/python/*.txt "$src"/locks/ruby/*.txt; do
    [[ -e "$file" || -L "$file" ]] || continue
    rel="${file#"$src"/}"
    printf '%s\n' "$rel"
  done
}

validate_snapshot_sources() {
  # validate_snapshot_sources <source_dir> — fail closed unless every required
  # installer file and lock file is a regular non-symlink file.
  local src="$1" file found_py=0 found_rb=0
  local -a required=(
    scripts/install-vps.sh lib/vps/common.sh lib/vps/logging.sh lib/vps/fs.sh
    lib/vps/runtime.sh lib/vps/manifest.sh lib/vps/stamps.sh
    lib/vps/downloads.sh lib/vps/tools.sh lib/vps/snapshot.sh
    scripts/vps/90-verify.sh
  )
  [[ -d "$src" && ! -L "$src" ]] || die "invalid snapshot source directory: $src"
  for file in "${required[@]}"; do
    [[ -f "$src/$file" && ! -L "$src/$file" ]] || die "missing or symlinked installer file: $file"
  done
  file="$src/manifests/vps-hunting-server.ini"
  [[ -f "$file" && ! -L "$file" ]] || die "missing or symlinked manifest doc: $file"
  for file in "$src"/lib/vps/*.sh; do
    [[ -e "$file" || -L "$file" ]] || continue
    [[ -f "$file" && ! -L "$file" ]] || die "missing or symlinked lib file: $file"
  done
  for file in "$src"/locks/python/*.txt; do
    [[ -e "$file" || -L "$file" ]] || continue
    [[ -f "$file" && ! -L "$file" ]] || die "missing or symlinked lock file: $file"
    found_py=1
  done
  for file in "$src"/locks/ruby/*.txt; do
    [[ -e "$file" || -L "$file" ]] || continue
    [[ -f "$file" && ! -L "$file" ]] || die "missing or symlinked lock file: $file"
    found_rb=1
  done
  (( found_py == 1 )) || die "missing Python lock files in $src/locks/python"
  (( found_rb == 1 )) || die "missing Ruby lock files in $src/locks/ruby"
}

stage_verify_snapshot() {
  # stage_verify_snapshot <source_dir> [dest_dir] — atomically install a
  # root-owned snapshot; no-op under --dry-run or when not root.
  local src="${1:?snapshot source directory required}"
  local dest="${2:-$VPS_SNAPSHOT_DIR}"
  local base tmp rel src_rel mode
  (( DRY_RUN )) && return 0
  [[ ${EUID:-$(id -u)} -eq 0 ]] || return 0
  validate_snapshot_sources "$src"
  base="$(dirname "$dest")"
  [[ -L "$base" ]] && die "refusing symlinked runtime directory: $base"
  install -d -m 0755 -o root -g root "$base"
  chown root:root "$base"
  chmod 0755 "$base"
  [[ -L "$dest" ]] && die "refusing symlinked verify snapshot directory: $dest"
  tmp="$(mktemp -d "$base/.installer.XXXXXX")" || die "mktemp failed for verify snapshot"
  register_temp_path "$tmp"
  install -d -m 0755 -o root -g root \
    "$tmp/lib" "$tmp/lib/vps" "$tmp/scripts" "$tmp/scripts/vps" \
    "$tmp/manifests" "$tmp/locks" "$tmp/locks/python" "$tmp/locks/ruby"
  while IFS= read -r rel; do
    src_rel="$rel"
    case "$rel" in
      install-vps.sh) src_rel="scripts/install-vps.sh"; mode=0755 ;;
      scripts/vps/90-verify.sh) mode=0755 ;;
      *) mode=0644 ;;
    esac
    install_file_atomic "$src/$src_rel" "$tmp/$rel" "$mode" root root
  done < <(snapshot_manifest_files "$src")
  chown -R root:root "$tmp"
  chmod -R go-w,a+rX "$tmp"
  rm -rf -- "$dest"
  mv -- "$tmp" "$dest"
}
