#!/usr/bin/env bash
# =============================================================================
#  lib/vps/tools.sh — pinned Go/pipx/gem/git-python tool installers and
#  stage dispatcher (sourced by lib/vps/common.sh).
# =============================================================================
# shellcheck shell=bash

install_go_tool() {
  local name="$1" pkg="$2" version="$3"
  local key artifact="$BIN_DIR/$name" tmp
  key="$(tool_stamp_key go "$pkg" "$version" "$name")"
  if (( ! FORCE )) && stamp_matches "$name" "$key" "$artifact" && [[ -x "$artifact" ]]; then
    log "[skip] $name already installed ($version)"
    SKIPPED=$((SKIPPED + 1))
    return 0
  fi
  if (( DRY_RUN )); then
    if [[ "$name" == "nuclei" ]]; then
      log "[dry-run] go install ${pkg}@${version} -> $VPS_HUNT_PREFIX/bin/nuclei (wrapper: $artifact, auto-update disabled)"
    else
      log "[dry-run] go install ${pkg}@${version} -> $artifact"
    fi
    INSTALLED=$((INSTALLED + 1))
    return 0
  fi
  ensure_build_dirs
  run_as_hunter go install "${pkg}@${version}"
  [[ -x "$GO_STAGE_BIN/$name" ]] || die "go install ${pkg}@${version} did not produce $GO_STAGE_BIN/$name"
  if [[ "$name" == "nuclei" ]]; then
    local real="$VPS_HUNT_PREFIX/bin/nuclei"
    install_binary_atomic "$GO_STAGE_BIN/$name" "$real" 0755
    rm -f "$GO_STAGE_BIN/$name"
    tmp="$(mktemp "$BIN_DIR/.${name}.XXXXXX")"
    # shellcheck disable=SC2016
    {
      printf '#!/bin/bash\n'
      printf 'set -Eeuo pipefail\n'
      printf 'umask 027\n'
      printf 'export NUCLEI_TEMPLATES_DIR=%q\n' "$VPS_HUNT_PREFIX/nuclei-templates"
      printf 'for arg in "$@"; do\n'
      printf '  case "$arg" in\n'
      printf '    -duc|-duc=*|-disable-update-check|-disable-update-check=*|--disable-update-check|--disable-update-check=*)\n'
      printf '      exec %q "$@"\n' "$real"
      printf '      ;;\n'
      printf '  esac\n'
      printf 'done\n'
      printf 'exec %q -duc "$@"\n' "$real"
    } > "$tmp"
    chmod 0755 "$tmp"
    mv -f "$tmp" "$artifact"
  else
    install_binary_atomic "$GO_STAGE_BIN/$name" "$artifact" 0755
    rm -f "$GO_STAGE_BIN/$name"
  fi
  write_stamp "$name" "$key" "$artifact"
  log "[ok] installed $name ($version)"
  INSTALLED=$((INSTALLED + 1))
}

install_pipx_tool() {
  local name="$1" pkg="$2" version="$3"
  local key artifact="$BIN_DIR/$name" venv_dir="$PIPX_HOME/venvs/$name"
  local lock="$PY_LOCK_DIR/$name.txt" staged_lock staged_build script tmp
  key="$(tool_stamp_key pipx "$pkg" "$version" "$name")"
  if (( ! FORCE )) && stamp_matches "$name" "$key" "$artifact" && [[ -x "$artifact" ]]; then
    log "[skip] $name already installed ($version)"
    SKIPPED=$((SKIPPED + 1))
    return 0
  fi
  if (( DRY_RUN )); then
    log "[dry-run] locked venv install ${pkg}==${version} -> $artifact"
    INSTALLED=$((INSTALLED + 1))
    return 0
  fi
  ensure_build_dirs
  staged_lock="$LOCK_STAGE_DIR/python-$name.txt"
  staged_build="$LOCK_STAGE_DIR/build.txt"
  stage_lock_file "$lock" "$staged_lock"
  stage_lock_file "$BUILD_LOCK" "$staged_build"
  validate_python_lock "$staged_lock" "$pkg" "$version"
  validate_python_lock "$staged_build"
  reset_hunter_dir "$venv_dir" 0755
  run_as_hunter python3 -m venv "$venv_dir"
  run_as_hunter "$venv_dir/bin/pip" install --no-cache-dir --disable-pip-version-check --no-input \
    --only-binary=:all: --require-hashes -r "$staged_build"
  run_as_hunter "$venv_dir/bin/pip" install --no-cache-dir --disable-pip-version-check --no-input \
    --no-build-isolation --require-hashes -r "$staged_lock"
  script="$venv_dir/bin/$name"
  [[ -x "$script" && ! -L "$script" ]] || die "locked install for $name did not produce $script"
  make_hunter_readable "$venv_dir"
  tmp="$(mktemp "$BIN_DIR/.${name}.XXXXXX")"
  {
    printf '#!/bin/bash\n'
    printf 'set -Eeuo pipefail\n'
    printf 'umask 027\n'
    printf 'unset PYTHONPATH PYTHONHOME PYTHONSTARTUP LD_PRELOAD LD_LIBRARY_PATH\n'
    printf 'exec %q "$@"\n' "$script"
  } > "$tmp"
  chmod 0755 "$tmp"
  mv -f "$tmp" "$artifact"
  write_stamp "$name" "$key" "$artifact"
  log "[ok] installed $name ($version)"
  INSTALLED=$((INSTALLED + 1))
}

install_gem_tool() {
  local name="$1" gem="$2" version="$3"
  local key artifact="$BIN_DIR/$name" stub="$GEM_BIN_DIR/$name"
  local lock="$RB_LOCK_DIR/$name.txt" staged_lock gem_src
  local gname gver gsha gemfile download_tmp target tmp
  key="$(tool_stamp_key gem "$gem" "$version" "$name")"
  if (( ! FORCE )) && stamp_matches "$name" "$key" "$artifact" && [[ -x "$artifact" ]]; then
    log "[skip] $name already installed ($version)"
    SKIPPED=$((SKIPPED + 1))
    return 0
  fi
  if (( DRY_RUN )); then
    log "[dry-run] hash-locked gem install ${gem} ${version} -> $artifact"
    INSTALLED=$((INSTALLED + 1))
    return 0
  fi
  ensure_build_dirs
  staged_lock="$LOCK_STAGE_DIR/ruby-$name.txt"
  stage_lock_file "$lock" "$staged_lock"
  validate_gem_lock "$staged_lock" "$gem" "$version"
  gem_src="$BUILD_DIR/src/gems-$name"
  [[ -L "$gem_src" ]] && die "refusing symlinked gem staging directory: $gem_src"
  rm -rf -- "$gem_src"
  install -d -m 0755 -o root -g "$HUNTER_GROUP" "$gem_src"
  register_temp_path "$gem_src"
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    read -r gname gver gsha _ <<< "$line"
    gemfile="$gem_src/${gname}-${gver}.gem"
    download_tmp="$(mktemp "$gem_src/.download.XXXXXX")"
    curl_secure -o "$download_tmp" "https://rubygems.org/downloads/${gname}-${gver}.gem"
    verify_sha256 "$download_tmp" "$gsha"
    install -m 0644 -o root -g "$HUNTER_GROUP" "$download_tmp" "$gemfile"
    rm -f "$download_tmp"
  done < "$staged_lock"
  reset_hunter_dir "$GEM_HOME_DIR" 0755
  reset_hunter_dir "$GEM_BIN_DIR" 0755
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    read -r gname gver _ <<< "$line"
    gemfile="$gem_src/${gname}-${gver}.gem"
    if [[ "$gname" == "nokogiri" ]]; then
      run_as_hunter gem install --local --ignore-dependencies --no-document \
        --install-dir "$GEM_HOME_DIR" --bindir "$GEM_BIN_DIR" "$gemfile" -- --use-system-libraries
    else
      run_as_hunter gem install --local --ignore-dependencies --no-document \
        --install-dir "$GEM_HOME_DIR" --bindir "$GEM_BIN_DIR" "$gemfile"
    fi
  done < "$staged_lock"
  [[ -x "$stub" && ! -L "$stub" ]] || die "gem install ${gem} ${version} did not produce $stub"
  make_hunter_readable "$GEM_HOME_DIR"
  make_hunter_readable "$GEM_BIN_DIR"
  rm -rf -- "$gem_src"
  target="$stub"
  tmp="$(mktemp "$BIN_DIR/.${name}.XXXXXX")"
  {
    printf '#!/bin/bash\n'
    printf 'set -Eeuo pipefail\n'
    printf 'umask 027\n'
    printf 'unset RUBYOPT RUBYLIB LD_PRELOAD LD_LIBRARY_PATH GEM_HOME GEM_PATH\n'
    printf 'export GEM_HOME=%q GEM_PATH=%q\n' "$GEM_HOME_DIR" "$GEM_HOME_DIR"
    printf 'exec %q "$@"\n' "$target"
  } > "$tmp"
  chmod 0755 "$tmp"
  mv -f "$tmp" "$artifact"
  write_stamp "$name" "$key" "$artifact"
  log "[ok] installed $name ($version)"
  INSTALLED=$((INSTALLED + 1))
}

install_gitpy_tool() {
  local name="$1" url="$2" sha="$3" entry="$4" deps="$5" workdir="$6"
  local key artifact="$BIN_DIR/$name"
  local tool_dir="$VPS_HUNT_PREFIX/tools/$name"
  local venv_dir="$VPS_HUNT_PREFIX/venvs/$name"
  local build_src="$BUILD_DIR/src/build-$name"
  local lock="$PY_LOCK_DIR/$name.txt" staged_lock staged_build
  local has_deps=0 target tmp
  key="$(tool_stamp_key gitpy "$url" "$sha" "$name" "$entry" "$deps" "$workdir")"
  if (( ! FORCE )) && stamp_matches "$name" "$key" "$artifact" && [[ -x "$artifact" ]]; then
    log "[skip] $name already installed (${sha:0:12})"
    SKIPPED=$((SKIPPED + 1))
    return 0
  fi
  if (( DRY_RUN )); then
    log "[dry-run] locked install $name from $url@${sha:0:12} into $venv_dir"
    INSTALLED=$((INSTALLED + 1))
    return 0
  fi
  ensure_build_dirs
  staged_lock="$LOCK_STAGE_DIR/python-$name.txt"
  staged_build="$LOCK_STAGE_DIR/build.txt"
  stage_lock_file "$lock" "$staged_lock"
  stage_lock_file "$BUILD_LOCK" "$staged_build"
  validate_python_lock "$staged_lock"
  validate_python_lock "$staged_build"
  if grep -qE '^[A-Za-z0-9]' "$staged_lock"; then
    has_deps=1
  fi
  fetch_pinned "$url" "$sha" "$tool_dir"
  make_hunter_readable "$tool_dir"
  [[ -L "$build_src" ]] && die "refusing symlinked build directory: $build_src"
  rm -rf -- "$build_src"
  install -d -m 0755 -o root -g root "$build_src"
  register_temp_path "$build_src"
  cp -a "$tool_dir/." "$build_src/"
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    chown -R "$HUNTER_USER:$HUNTER_GROUP" "$build_src"
  fi
  reset_hunter_dir "$venv_dir" 0755
  run_as_hunter python3 -m venv "$venv_dir"
  run_as_hunter "$venv_dir/bin/pip" install --no-cache-dir --disable-pip-version-check --no-input \
    --only-binary=:all: --require-hashes -r "$staged_build"
  if (( has_deps )); then
    run_as_hunter "$venv_dir/bin/pip" install --no-cache-dir --disable-pip-version-check --no-input \
      --no-build-isolation --require-hashes -r "$staged_lock"
  fi
  if [[ "$entry" == "." ]]; then
    run_as_hunter "$venv_dir/bin/pip" install --no-cache-dir --disable-pip-version-check --no-input \
      --no-deps --no-build-isolation "$build_src"
    target="$venv_dir/bin/$name"
    [[ -x "$target" && -f "$target" && ! -L "$target" ]] || die "locked install for $name did not create $target"
  else
    target="$tool_dir/$entry"
    [[ -f "$target" && ! -L "$target" && -r "$target" ]] || die "entry script for $name not found or is a symlink: $target"
  fi
  rm -rf -- "$build_src"
  make_hunter_readable "$venv_dir"
  tmp="$(mktemp "$BIN_DIR/.${name}.XXXXXX")"
  # shellcheck disable=SC2016
  {
    printf '#!/bin/bash\n'
    printf 'set -Eeuo pipefail\n'
    printf 'umask 027\n'
    printf 'export PYTHONNOUSERSITE=1\n'
    printf 'unset PYTHONPATH PYTHONHOME PYTHONSTARTUP LD_PRELOAD LD_LIBRARY_PATH\n'
    if [[ "$workdir" == "tool" ]]; then
      printf 'work_dir="${HOME:?HOME must be set}/.local/state/vps-hunting/work/%s"\n' "$name"
      printf 'mkdir -p -- "$work_dir"\n'
      printf 'chmod 0700 "$work_dir" 2>/dev/null || true\n'
      printf 'for item in %q/*; do\n' "$tool_dir"
      printf '  [[ -f "$item" ]] || continue\n'
      printf '  base="${item##*/}"\n'
      printf '  if [[ ! -e "$work_dir/$base" && ! -L "$work_dir/$base" ]]; then\n'
      printf '    ln -s -- "$item" "$work_dir/$base"\n'
      printf '  fi\n'
      printf 'done\n'
      printf 'cd -- "$work_dir"\n'
    fi
    if [[ "$entry" == "." ]]; then
      printf 'exec %q "$@"\n' "$target"
    else
      printf 'exec %q %q "$@"\n' "$venv_dir/bin/python" "$target"
    fi
  } > "$tmp"
  chmod 0755 "$tmp"
  mv -f "$tmp" "$artifact"
  write_stamp "$name" "$key" "$artifact"
  log "[ok] installed $name (${sha:0:12})"
  INSTALLED=$((INSTALLED + 1))
}

process_tool_stage() {
  local stage="$1"
  local name type version source entry deps row_stage workdir verify_cmd
  local found=0
  # shellcheck disable=SC2034
  while IFS=$'\t' read -r name type version source entry deps row_stage workdir verify_cmd; do
    [[ -z "$name" || "$name" == \#* || -z "$type" ]] && continue
    [[ "$row_stage" == "$stage" ]] || continue
    found=1
    case "$type" in
      go) install_go_tool "$name" "$source" "$version" ;;
      pipx) install_pipx_tool "$name" "$source" "$version" ;;
      gem) install_gem_tool "$name" "$source" "$version" ;;
      gitpy) install_gitpy_tool "$name" "$source" "$version" "$entry" "$deps" "$workdir" ;;
      *) die "unknown tool type '$type' for $name" ;;
    esac
  done < <(manifest_lines)
  if (( ! found )); then
    warn "no tool rows found for stage '$stage'"
  fi
}

finish_stage() {
  log "done: $INSTALLED installed, $SKIPPED skipped, $WARNED warning(s)"
}
