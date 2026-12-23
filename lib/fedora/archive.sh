#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/archive.sh — fail-closed download verification and safe extraction
#  (sourced by lib/fedora/common.sh).
# =============================================================================

verify_archive() {
    # verify_archive <file> <expected-sha256> <label>
    # Fail closed: an empty or malformed pin is an error, never a warning.
    local file=$1 expected=${2:-} label=${3:-$1}
    [[ -f $file && ! -L $file ]] || die "Archive not found or is a symlink: $file"
    [[ -n $expected ]] || die "No sha256 pinned for ${label} — refusing unverified archive."
    [[ $expected =~ ^[0-9a-fA-F]{64}$ ]] || die "Invalid sha256 pin for ${label}: $expected"
    expected=${expected,,}
    if ! sha256_matches "$file" "$expected"; then
        rm -f "$file"
        die "sha256 mismatch for ${label}: $file"
    fi
    _log_write "SHA256 OK ${label}: ${expected}"
}

sha256_file() {
    sha256sum "$1" 2>/dev/null | awk '{print $1}'
}

sha256_matches() {
    # sha256_matches <file> <expected-sha256> — non-destructive, regular file
    # only (symlinks rejected), validates the pin before comparing.
    local file=$1 expected=${2:-}
    [[ -n $expected && $expected =~ ^[0-9a-fA-F]{64}$ ]] || return 1
    [[ -f $file && ! -L $file ]] || return 1
    expected=${expected,,}
    [[ "$(sha256_file "$file")" == "$expected" ]]
}

download_verified() {
    # download_verified <url> <sha256> <dest> <label> [curl-retry-args...]
    # Downloads as the target user into a verified destination. Callers are
    # expected to guard dry-run before invoking this (like other mutators).
    local url=$1 sha=$2 dest=$3 label=${4:-$1}
    shift 4 || true
    local -a curl_opts=(--retry 3)
    (( $# )) && curl_opts=("$@")
    [[ -n $url && $url == https://* ]] || die "download_verified: refusing non-HTTPS URL: ${url:-empty}"
    [[ -n $sha && $sha =~ ^[0-9a-fA-F]{64}$ ]] || die "download_verified: invalid/missing sha256 for ${label}"
    [[ $dest == /* ]] || die "download_verified: destination must be absolute: $dest"
    [[ -L $dest ]] && die "Refusing symlinked download destination: $dest"
    if (( DRY_RUN )); then
        info "[dry-run] would download ${label} (sha256 ${sha:0:12}...): ${url} -> ${dest}"
        _log_write "DRYRUN download ${label} ${url} -> ${dest}"
        return 0
    fi
    run_as_user rm -f -- "$dest"
    run_as_user curl -fsSL "${curl_opts[@]}" -o "$dest" "$url"
    verify_archive "$dest" "$sha" "$label"
}

ensure_downloaded_verified() {
    # ensure_downloaded_verified <url> <sha256> <dest> <label> [curl-retry-args...]
    # Reuses an existing matching archive; otherwise removes and re-downloads.
    local url=$1 sha=$2 dest=$3 label=${4:-$1}
    shift 4 || true
    [[ -n $url && $url == https://* ]] || die "ensure_downloaded_verified: refusing non-HTTPS URL: ${url:-empty}"
    [[ -n $sha && $sha =~ ^[0-9a-fA-F]{64}$ ]] || die "ensure_downloaded_verified: invalid/missing sha256 for ${label}"
    [[ $dest == /* ]] || die "ensure_downloaded_verified: destination must be absolute: $dest"
    [[ -L $dest ]] && die "Refusing symlinked download destination: $dest"
    if [[ -f $dest ]] && sha256_matches "$dest" "$sha"; then
        _log_write "SHA256 OK (cached) ${label}: ${sha,,}"
        return 0
    fi
    download_verified "$url" "$sha" "$dest" "$label" "$@"
}

assert_safe_archive() {
    # assert_safe_archive <archive> <tar|zip> — reject absolute paths, parent
    # traversal, escaping links, and device/FIFO entries before extraction.
    local file=$1 kind=$2
    command -v python3 >/dev/null 2>&1 || die "python3 is required to validate archives."
    python3 - "$file" "$kind" <<'PY' || die "Unsafe archive rejected: $file"
import posixpath
import sys
import tarfile
import zipfile

path, kind = sys.argv[1], sys.argv[2]


def clean_parts(name):
    if not name or "\x00" in name:
        raise ValueError("empty/NUL entry name")
    name = name.replace("\\", "/")
    if name.startswith("/"):
        raise ValueError(f"absolute path: {name}")
    parts = [p for p in name.split("/") if p not in ("", ".")]
    if any(p == ".." for p in parts):
        raise ValueError(f"parent traversal: {name}")
    return parts


def check_link(name, target, hardlink=False):
    if not target or "\x00" in target:
        raise ValueError(f"invalid link target for {name}")
    target = target.replace("\\", "/")
    if target.startswith("/"):
        raise ValueError(f"absolute link target: {name} -> {target}")
    base = "" if hardlink else posixpath.dirname(name.replace("\\", "/"))
    resolved = posixpath.normpath(posixpath.join(base, target))
    if resolved == ".." or resolved.startswith("../"):
        raise ValueError(f"escaping link: {name} -> {target}")


try:
    if kind == "tar":
        with tarfile.open(path, "r:*") as tf:
            for m in tf.getmembers():
                clean_parts(m.name)
                if m.issym():
                    check_link(m.name, m.linkname)
                elif m.islnk():
                    check_link(m.name, m.linkname, hardlink=True)
                elif m.isdev() or m.isfifo():
                    raise ValueError(f"special file entry: {m.name}")
    elif kind == "zip":
        with zipfile.ZipFile(path) as zf:
            for info in zf.infolist():
                clean_parts(info.filename)
                mode = (info.external_attr >> 16) & 0o170000
                if mode == 0o120000:
                    target = zf.read(info).decode("utf-8", "replace").strip()
                    check_link(info.filename, target)
    else:
        raise ValueError(f"unsupported archive kind: {kind}")
except Exception as exc:
    print(f"unsafe archive entry: {exc}", file=sys.stderr)
    sys.exit(1)
PY
}
