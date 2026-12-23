#!/usr/bin/env bash
# =============================================================================
#  lib/vps/downloads.sh — hardened HTTPS/git helpers and safe archive
#  extraction (sourced by lib/vps/common.sh).
# =============================================================================
# shellcheck shell=bash

curl_secure() {
  curl --disable --fail --silent --show-error --location --globoff --retry 3 \
    --proto '=https' --proto-redir '=https' --tlsv1.2 \
    --connect-timeout 15 --max-time 600 "$@"
}

git_secure() {
  git \
    -c core.hooksPath=/dev/null \
    -c core.fsmonitor=false \
    -c init.templateDir= \
    -c protocol.allow=never \
    -c protocol.https.allow=always \
    -c http.sslVerify=true \
    -c transfer.fsckObjects=true \
    -c submodule.recurse=false \
    -c advice.detachedHead=false \
    "$@"
}

extract_tar_safe() {
  local archive="$1" dest="$2" strip="${3:-0}" allow_links="${4:-0}"
  local entry line mode
  [[ -f "$archive" && ! -L "$archive" && -d "$dest" ]] || die "invalid tar extraction arguments"
  LC_ALL=C tar -tzf "$archive" >/dev/null 2>&1 || die "invalid or unreadable tar archive: $archive"
  while IFS= read -r entry; do
    [[ -z "$entry" ]] && continue
    [[ "$entry" == /* ]] && die "archive contains an absolute path: $entry"
    case "/$entry/" in
      *"/../"*) die "archive contains a parent traversal path: $entry" ;;
    esac
  done < <(LC_ALL=C tar -tzf "$archive")
  while IFS= read -r line; do
    mode="${line%% *}"
    case "${mode:0:1}" in
      -|d) ;;
      l|h)
        [[ "$allow_links" == "1" ]] || die "archive contains a link entry: $line"
        ;;
      *) die "archive contains an unsupported entry type: $line" ;;
    esac
  done < <(LC_ALL=C tar -tvzf "$archive")
  LC_ALL=C tar --no-same-owner --no-same-permissions --no-overwrite-dir \
    -C "$dest" --strip-components="$strip" -xzf "$archive"
}

fetch_pinned() {
  local url="$1" sha="$2" dest="$3"
  local url_re='^https://[A-Za-z0-9._~:/?#@!$&()*+,;=%-]+$'
  local tmp got status parent
  [[ "$url" =~ $url_re ]] || die "refusing invalid or non-HTTPS git URL: $url"
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die "refusing invalid git commit: $sha"
  [[ -L "$dest" ]] && die "refusing symlinked destination: $dest"
  [[ -L "$dest/.git" ]] && die "refusing symlinked git metadata: $dest/.git"
  if [[ -d "$dest/.git" ]] && [[ "$(git_secure -C "$dest" rev-parse HEAD 2>/dev/null || true)" == "$sha" ]] \
    && status="$(git_secure -C "$dest" status --porcelain 2>/dev/null)" && [[ -z "$status" ]]; then
    log "[skip] $dest already at ${sha:0:12}"
    return 0
  fi
  if (( DRY_RUN )); then
    log "[dry-run] fetch $url@${sha:0:12} -> $dest"
    return 0
  fi
  parent="$(dirname "$dest")"
  mkdir -p "$parent"
  [[ ! -L "$parent" ]] || die "refusing symlinked destination parent: $parent"
  tmp="$(mktemp -d "$parent/.fetch.XXXXXX")" || die "mktemp failed"
  register_temp_path "$tmp"
  run_cmd git_secure -C "$tmp" init -q --template=
  run_cmd git_secure -C "$tmp" remote add origin "$url"
  run_cmd git_secure -C "$tmp" fetch -q --depth 1 --no-tags origin "$sha" || die "failed to fetch $url@$sha"
  run_cmd git_secure -C "$tmp" checkout -q --detach FETCH_HEAD || die "failed to checkout $url@$sha"
  got="$(git_secure -C "$tmp" rev-parse HEAD)"
  if [[ "$got" != "$sha" ]]; then
    die "git checkout mismatch for $url: expected $sha, got $got"
  fi
  rm -rf -- "$dest"
  mv "$tmp" "$dest"
  chmod -R go-w "$dest"
}
