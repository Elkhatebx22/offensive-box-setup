#!/usr/bin/env bash
# 00-bootstrap.sh — apt packages and the pinned Go toolchain.
set -Eeuo pipefail

_src="${BASH_SOURCE[0]}"
if [[ "$_src" == */* ]]; then _dir="${_src%/*}"; else _dir="."; fi
SCRIPT_DIR="$(cd "$_dir/../.." && pwd)"
# shellcheck source=../../lib/vps/common.sh
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/vps/common.sh"

need_root
init_logging "bootstrap"
detect_os

install_apt_packages() {
  local -a packages
  mapfile -t packages < <(list_apt_packages)
  if (( ${#packages[@]} == 0 )); then
    die "no packages found in $PACKAGES_FILE"
  fi
  log "apt packages (${#packages[@]}): ${packages[*]}"
  if (( DRY_RUN )); then
    log "[dry-run] apt-get update"
    log "[dry-run] apt-get install -y --no-install-recommends ${packages[*]}"
    return 0
  fi
  run_cmd apt-get update
  run_cmd apt-get install -y --no-install-recommends \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold \
    -- "${packages[@]}"
}

ensure_hunter_user() {
  if (( DRY_RUN )); then
    log "[dry-run] ensure runtime user $HUNTER_USER and home $HUNTER_HOME"
    return 0
  fi
  [[ -L "$HUNTER_HOME" ]] && die "refusing symlinked runtime home: $HUNTER_HOME"
  if ! getent group "$HUNTER_GROUP" >/dev/null 2>&1; then
    run_cmd groupadd --system "$HUNTER_GROUP"
  fi
  if ! id -u "$HUNTER_USER" >/dev/null 2>&1; then
    run_cmd useradd --create-home --home-dir "$HUNTER_HOME" --gid "$HUNTER_GROUP" \
      --shell /bin/bash --comment "VPS hunting runtime" "$HUNTER_USER"
  else
    local actual_home
    actual_home="$(getent passwd "$HUNTER_USER" | cut -d: -f6)"
    [[ "$actual_home" == "$HUNTER_HOME" ]] || die "user $HUNTER_USER has home '$actual_home' (expected $HUNTER_HOME)"
  fi
  run_cmd install -d -m 0750 -o "$HUNTER_USER" -g "$HUNTER_GROUP" "$HUNTER_HOME"
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    chown "$HUNTER_USER:$HUNTER_GROUP" "$HUNTER_HOME"
    chmod 0750 "$HUNTER_HOME"
  fi
  ensure_build_dirs
}

install_go() {
  local arch sha url tarball
  [[ -L /usr/local/go ]] && die "refusing symlinked /usr/local/go"
  arch="$(dpkg --print-architecture 2>/dev/null || echo amd64)"
  case "$arch" in
    amd64) sha="$GO_SHA256_AMD64" ;;
    arm64) sha="$GO_SHA256_ARM64" ;;
    *)
      if (( DRY_RUN )); then
        warn "unsupported architecture '$arch' (dry-run continues)"
        sha="(unknown)"
      else
        die "unsupported architecture for Go tarball: $arch"
      fi
      ;;
  esac

  if [[ -x /usr/local/go/bin/go ]] && /usr/local/go/bin/go version 2>/dev/null | grep -q "go${GO_VERSION} "; then
    log "Go ${GO_VERSION} already installed"
    if (( ! DRY_RUN )); then
      ln -sfn /usr/local/go/bin/go /usr/local/bin/go
      ln -sfn /usr/local/go/bin/gofmt /usr/local/bin/gofmt
    fi
    return 0
  fi

  url="https://go.dev/dl/go${GO_VERSION}.linux-${arch}.tar.gz"
  if (( DRY_RUN )); then
    log "[dry-run] download $url (sha256 $sha)"
    log "[dry-run] extract to /usr/local/go and symlink go/gofmt into /usr/local/bin"
    return 0
  fi

  make_temp_file go
  tarball="$TMP_PATH"
  run_cmd curl_secure -o "$tarball" "$url"
  verify_sha256 "$tarball" "$sha"
  run_cmd rm -rf /usr/local/go
  run_cmd extract_tar_safe "$tarball" /usr/local 0
  rm -f "$tarball"
  run_cmd ln -sfn /usr/local/go/bin/go /usr/local/bin/go
  run_cmd ln -sfn /usr/local/go/bin/gofmt /usr/local/bin/gofmt
  log "installed $(/usr/local/go/bin/go version)"
}

install_apt_packages
ensure_hunter_user
install_go
finish_stage
