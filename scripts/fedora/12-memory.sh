#!/usr/bin/env bash
# =============================================================================
#  12-memory.sh (GNOME edition)
#  Conservative memory-pressure protection for Fedora 45:
#    - protects the active GNOME session via uresourced (MemoryLow=1G)
#    - adds an 8 GiB Btrfs swapfile at /var/swap/swapfile (priority 10)
#
#  Deliberately leaves zram primary, systemd-oomd, tuned/PPD, and vm.* sysctls
#  unchanged.  Run verification separately with scripts/fedora/99-verify.sh.
#
#  Usage: sudo ./scripts/fedora/12-memory.sh [--dry-run]
# =============================================================================
set -euo pipefail

DRY_RUN=0

# shellcheck source=../../lib/fedora/common.sh
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../../lib/fedora/common.sh"

FSTAB_FILE="${FSTAB_FILE:-/etc/fstab}"

usage() {
    cat <<EOF
Usage: sudo $0 [--dry-run]
  --dry-run   Show what would be done without changing the system.
  -h, --help  Show this help.

Applies the conservative memory plan:
  - sets [Global] MaxMemoryLow=1G and [ActiveUser] MemoryLow=1G in
    ${URESOURCED_CONF} so uresourced protects the desktop session
  - creates an 8 GiB Btrfs swapfile at ${SWAPFILE} on a dedicated
    ${SWAP_SUBVOL} subvolume, with priority ${SWAP_PRIORITY} (below zram's 100)
  - adds the swapfile to /etc/fstab and activates it

Intentionally NOT changed:
  - zram remains primary swap
  - systemd-oomd remains the OOM policy (earlyoom is not installed)
  - tuned/PPD profiles stay as they are
  - vm.swappiness, page-cluster, watermark, dirty_*, and overcommit sysctls
EOF
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    for a in "$@"; do
        case $a in
            --dry-run) DRY_RUN=1 ;;
            -h|--help) usage; exit 0 ;;
            *) echo "Unknown option: $a" >&2; usage >&2; exit 1 ;;
        esac
    done
fi

set_uresourced_config() {
    local out line
    command -v python3 >/dev/null 2>&1 || die "python3 is required to update ${URESOURCED_CONF}."
    if ! out=$(python3 - "$URESOURCED_CONF" "$DRY_RUN" \
        Global MaxMemoryLow "$MEMORY_LOW" \
        ActiveUser MemoryLow "$MEMORY_LOW" <<'PY' 2>&1
import os
import re
import shutil
import sys
import tempfile
from pathlib import Path

path = Path(sys.argv[1])
dry_run = sys.argv[2] == "1"
args = sys.argv[3:]
updates = [(args[i], args[i + 1], args[i + 2]) for i in range(0, len(args), 3)]

if path.is_symlink():
    print(f"refusing symlinked configuration path: {path}", file=sys.stderr)
    sys.exit(1)
if not path.is_file():
    print(f"missing configuration file: {path}", file=sys.stderr)
    sys.exit(1)

original = path.read_text()
lines = original.splitlines(keepends=True)
actions = []
changed = False


def section_bounds(lines, section):
    start = None
    for idx, line in enumerate(lines):
        stripped = line.strip()
        if stripped.startswith("[") and stripped.endswith("]"):
            if start is not None:
                return start, idx
            if stripped[1:-1].strip() == section:
                start = idx + 1
    if start is not None:
        return start, len(lines)
    return None


for section, key, value in updates:
    bounds = section_bounds(lines, section)
    if bounds is None:
        if lines and not lines[-1].endswith("\n"):
            lines[-1] += "\n"
        if lines and lines[-1].strip():
            lines.append("\n")
        lines.append(f"[{section}]\n")
        lines.append(f"{key}={value}\n")
        actions.append(f"add [{section}] {key}={value}")
        changed = True
        continue

    start, end = bounds
    pattern = re.compile(r"^\s*" + re.escape(key) + r"\s*=")
    active = [idx for idx in range(start, end) if pattern.match(lines[idx])]
    if active:
        updated_any = False
        for idx in active:
            old = lines[idx].split("=", 1)[1].strip()
            if old != value:
                newline = "\n" if lines[idx].endswith("\n") else ""
                lines[idx] = f"{key}={value}{newline}"
                updated_any = True
        if updated_any:
            actions.append(f"set [{section}] {key}={value}")
            changed = True
        else:
            actions.append(f"already set [{section}] {key}={value}")
        continue

    insert_at = end
    while insert_at > start and lines[insert_at - 1].strip() == "":
        insert_at -= 1
    if insert_at > 0 and not lines[insert_at - 1].endswith("\n"):
        lines[insert_at - 1] += "\n"
    lines.insert(insert_at, f"{key}={value}\n")
    actions.append(f"add [{section}] {key}={value}")
    changed = True

if dry_run:
    for action in actions:
        prefix = "would " if action.startswith(("add ", "set ")) else ""
        print(f"[dry-run] {prefix}{action} in {path}")
else:
    if changed:
        backup = path.with_name(path.name + ".bak-12-memory")
        if not backup.exists():
            shutil.copy2(path, backup)
            print(f"backup created: {backup}")
        mode = path.stat().st_mode & 0o777
        fd, tmp = tempfile.mkstemp(prefix=path.name + ".tmp.", dir=str(path.parent))
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write("".join(lines))
                fh.flush()
                os.fsync(fh.fileno())
            os.chmod(tmp, mode)
            os.replace(tmp, path)
        except Exception:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise
    for action in actions:
        print(f"{action} in {path}")
PY
    ); then
        die "Failed to update ${URESOURCED_CONF}: ${out}"
    fi
    while IFS= read -r line; do
        [[ -n $line ]] || continue
        info "$line"
    done <<< "$out"
}

reload_user_manager() {
    if [[ $DRY_RUN == 1 ]]; then
        info "[dry-run] would reload ${TARGET_USER}'s systemd user manager (if logged in)"
        _log_write "DRYRUN systemctl --user daemon-reload (${TARGET_USER})"
        return 0
    fi
    if [[ ! -S /run/user/$TARGET_UID/bus ]]; then
        info "No active D-Bus session for ${TARGET_USER}; log out/in to apply session.slice protection."
        return 0
    fi
    info "Reloading systemd user manager for ${TARGET_USER}..."
    if ! run_as_user_try systemctl --user daemon-reload; then
        warn "Could not reload ${TARGET_USER}'s systemd user manager; log out/in may be required."
    fi
}

show_memory_low() {
    local unit val
    for unit in user.slice "user-${TARGET_UID}.slice" "user@${TARGET_UID}.service"; do
        val=$(systemctl show "$unit" -p MemoryLow --value 2>/dev/null || true)
        info "  ${unit}: MemoryLow=${val:-?}"
        if [[ $DRY_RUN == 0 && -n $val && $val != "$MEMORY_LOW_BYTES" ]]; then
            warn "${unit} MemoryLow is ${val}, expected ${MEMORY_LOW_BYTES} (1 GiB); a re-login or reboot may be needed."
        fi
    done

    if [[ -S /run/user/$TARGET_UID/bus ]]; then
        val=$(run_as_user_capture systemctl --user show session.slice -p MemoryLow --value || true)
        info "  session.slice: MemoryLow=${val:-?}"
        if [[ $DRY_RUN == 0 && -n $val && $val != "$MEMORY_LOW_BYTES" ]]; then
            warn "session.slice MemoryLow is ${val}, expected ${MEMORY_LOW_BYTES} (1 GiB); log out and back in or reboot."
        fi
    else
        info "  session.slice: no active user manager to query"
    fi
}

ensure_btrfs_layout() {
    local fstype
    fstype=$(findmnt -no FSTYPE -T /var 2>/dev/null || true)
    [[ $fstype == btrfs ]] || die "/var is not on Btrfs (found: ${fstype:-unknown}); this stage expects Fedora's Btrfs layout."
    command -v btrfs &>/dev/null || die "btrfs command not found (btrfs-progs missing)."
    command -v swapon &>/dev/null || die "swapon command not found."
    ok "Btrfs filesystem detected for /var."
}

ensure_swap_subvolume() {
    if [[ -e $SWAP_SUBVOL ]]; then
        [[ -d $SWAP_SUBVOL ]] || die "${SWAP_SUBVOL} exists but is not a directory."
        if [[ $DRY_RUN == 1 ]]; then
            info "Btrfs subvolume exists (not querying without root in dry-run): ${SWAP_SUBVOL}"
        elif btrfs subvolume show "$SWAP_SUBVOL" &>/dev/null; then
            ok "Btrfs subvolume already exists: ${SWAP_SUBVOL}"
        else
            die "${SWAP_SUBVOL} exists but is not a Btrfs subvolume; refusing to use it for swap isolation."
        fi
    elif [[ $DRY_RUN == 1 ]]; then
        info "[dry-run] would run: btrfs subvolume create ${SWAP_SUBVOL}"
        _log_write "DRYRUN btrfs subvolume create ${SWAP_SUBVOL}"
    else
        run btrfs subvolume create "$SWAP_SUBVOL"
    fi
}

ensure_swapfile() {
    local avail size mode
    if [[ -e $SWAPFILE ]]; then
        [[ -f $SWAPFILE && ! -L $SWAPFILE ]] || die "${SWAPFILE} exists but is not a regular file."
        size=$(stat -c %s "$SWAPFILE")
        if [[ $size != "$SWAP_SIZE_BYTES" ]]; then
            die "Existing ${SWAPFILE} is ${size} bytes, expected ${SWAP_SIZE_BYTES} (8 GiB); refusing to replace it."
        fi
        ok "Swapfile already exists: ${SWAPFILE} (${SWAP_SIZE})"
        mode=$(stat -c %a "$SWAPFILE")
        if [[ $mode != 600 ]]; then
            if [[ $DRY_RUN == 1 ]]; then
                info "[dry-run] would run: chmod 600 ${SWAPFILE}"
                _log_write "DRYRUN chmod 600 ${SWAPFILE}"
            else
                run chmod 600 "$SWAPFILE"
            fi
        else
            ok "Swapfile permissions are 600."
        fi
    else
        avail=$(df -B1 --output=avail /var 2>/dev/null | tail -n 1 | tr -d '[:space:]')
        [[ $avail =~ ^[0-9]+$ ]] || die "Could not determine free space on /var."
        if (( avail < SWAP_SIZE_BYTES + SWAP_HEADROOM_BYTES )); then
            die "Not enough free space on /var for an 8 GiB swapfile (available: ${avail} bytes)."
        fi
        if [[ $DRY_RUN == 1 ]]; then
            info "[dry-run] would run: btrfs filesystem mkswapfile --size ${SWAP_SIZE} ${SWAPFILE}"
            _log_write "DRYRUN btrfs filesystem mkswapfile --size ${SWAP_SIZE} ${SWAPFILE}"
            info "[dry-run] would run: chmod 600 ${SWAPFILE}"
            _log_write "DRYRUN chmod 600 ${SWAPFILE}"
        else
            run btrfs filesystem mkswapfile --size "$SWAP_SIZE" "$SWAPFILE"
            run chmod 600 "$SWAPFILE"
        fi
    fi

    if [[ $DRY_RUN == 0 && -e $SWAPFILE ]]; then
        if btrfs inspect-internal map-swapfile "$SWAPFILE" >/dev/null 2>&1; then
            ok "Btrfs swapfile layout validated (NOCOW, swap-compatible extents)."
        else
            die "${SWAPFILE} is not a valid Btrfs swapfile layout."
        fi
    fi
}

_fstab_swap_priority_state() {
    # 0: all matching entries have pri=$SWAP_PRIORITY; 1: one lacks it;
    # 2: no matching entry; 3: malformed matching entry.
    local fstab=$1 swapfile=$2 want="pri=${SWAP_PRIORITY}"
    awk -v p="$swapfile" -v want="$want" '
        function has_priority(opts,    n, parts, i) {
            n = split(opts, parts, ",")
            for (i = 1; i <= n; i++) {
                if (parts[i] == want) return 1
            }
            return 0
        }
        $1 == p {
            found = 1
            if (NF < 4) malformed = 1
            else if (!has_priority($4)) missing = 1
        }
        END {
            if (malformed) exit 3
            if (!found) exit 2
            if (missing) exit 1
            exit 0
        }
    ' "$fstab"
}

_fstab_write_swap_priority() {
    local fstab=$1 swapfile=$2 want="pri=${SWAP_PRIORITY}"
    awk -v p="$swapfile" -v want="$want" '
        function with_priority(opts,    n, parts, i, out) {
            n = split(opts, parts, ",")
            out = ""
            for (i = 1; i <= n; i++) {
                if (parts[i] == "" || parts[i] ~ /^pri=/) continue
                out = (out == "" ? parts[i] : out "," parts[i])
            }
            return (out == "" ? want : out "," want)
        }
        $1 == p {
            if (NF < 4) {
                malformed = 1
                next
            }
            $4 = with_priority($4)
        }
        { print }
        END { if (malformed) exit 3 }
    ' "$fstab"
}

ensure_fstab_entry() {
    local fstab=$FSTAB_FILE
    local backup="${fstab}.bak-12-memory"
    local state=0
    [[ -L $fstab ]] && die "Refusing symlinked fstab path: ${fstab}"
    [[ -f $fstab ]] || die "Missing fstab file: ${fstab}"
    _fstab_swap_priority_state "$fstab" "$SWAPFILE" || state=$?

    case $state in
        0)
            ok "${fstab} already references ${SWAPFILE} with pri=${SWAP_PRIORITY}."
            return 0
            ;;
        1)
            if [[ $DRY_RUN == 1 ]]; then
                info "[dry-run] would repair ${fstab} entry for ${SWAPFILE}: set pri=${SWAP_PRIORITY}"
                _log_write "DRYRUN repair ${fstab} entry for ${SWAPFILE} with pri=${SWAP_PRIORITY}"
                return 0
            fi
            ;;
        2)
            if [[ $DRY_RUN == 1 ]]; then
                info "[dry-run] would add to ${fstab}: ${FSTAB_ENTRY}"
                _log_write "DRYRUN append ${fstab}: ${FSTAB_ENTRY}"
                return 0
            fi
            ;;
        3)
            die "Malformed ${fstab} entry for ${SWAPFILE}; refusing to enforce pri=${SWAP_PRIORITY}."
            ;;
        *)
            die "Could not inspect ${fstab} for ${SWAPFILE} (status ${state})."
            ;;
    esac

    [[ -L $backup ]] && die "Refusing symlinked fstab backup path: ${backup}"
    local dir tmp backup_created=1
    dir=$(dirname "$fstab")
    tmp=$(mktemp "${dir}/.fstab.12-memory.XXXXXX") || die "mktemp failed for ${fstab}"
    if ! cp -a "$fstab" "$tmp"; then
        rm -f "$tmp"
        die "Failed to stage ${fstab} update."
    fi
    if (( state == 1 )); then
        if ! _fstab_write_swap_priority "$fstab" "$SWAPFILE" > "$tmp"; then
            rm -f "$tmp"
            die "Failed to stage ${fstab} priority repair."
        fi
    else
        if [[ -s $tmp && $(tail -c 1 "$tmp" | wc -l) -eq 0 ]]; then
            if ! printf '\n' >> "$tmp"; then
                rm -f "$tmp"
                die "Failed to stage ${fstab} update."
            fi
        fi
        if ! printf '%s\n' "$FSTAB_ENTRY" >> "$tmp"; then
            rm -f "$tmp"
            die "Failed to stage ${fstab} entry."
        fi
    fi

    local staged_state=0
    _fstab_swap_priority_state "$tmp" "$SWAPFILE" || staged_state=$?
    if (( staged_state != 0 )); then
        rm -f "$tmp"
        die "Staged ${fstab} update did not enforce pri=${SWAP_PRIORITY}."
    fi

    if [[ -e $backup ]]; then
        backup_created=0
    elif ! cp -a "$fstab" "$backup"; then
        rm -f "$tmp"
        die "Failed to back up ${fstab} to ${backup}."
    else
        info "Backed up ${fstab} to ${backup}."
    fi

    if ! mv -f "$tmp" "$fstab"; then
        rm -f "$tmp"
        if (( backup_created )); then
            rm -f "$backup"
        fi
        die "Failed to atomically update ${fstab}."
    fi
    if (( state == 1 )); then
        ok "Updated ${fstab} entry for ${SWAPFILE} with pri=${SWAP_PRIORITY}."
    else
        ok "Added fstab entry: ${FSTAB_ENTRY}"
    fi
    run systemctl daemon-reload
}

activate_swapfile() {
    if swapon --show=NAME --noheadings 2>/dev/null | awk '{$1=$1; print}' | grep -Fxq "$SWAPFILE"; then
        ok "Swapfile already active: ${SWAPFILE}"
    elif [[ $DRY_RUN == 1 ]]; then
        info "[dry-run] would run: swapon --priority ${SWAP_PRIORITY} ${SWAPFILE}"
        _log_write "DRYRUN swapon --priority ${SWAP_PRIORITY} ${SWAPFILE}"
    else
        run swapon --priority "$SWAP_PRIORITY" "$SWAPFILE"
    fi

    if [[ $DRY_RUN == 0 ]]; then
        local pri
        pri=$(swapon --show=NAME,PRIO --noheadings 2>/dev/null \
            | awk -v p="$SWAPFILE" '$1 == p { print $2; exit }')
        [[ -n $pri ]] || die "Swapfile is not active after swapon: ${SWAPFILE}"
        if [[ $pri != "$SWAP_PRIORITY" ]]; then
            warn "Swapfile priority is ${pri}, expected ${SWAP_PRIORITY}."
        else
            ok "Swapfile active at priority ${pri} (zram remains priority 100)."
        fi
    fi
}

main() {
    stage_init "GNOME Stage 12 — memory protection + swap fallback"
    detect_target_user
    ok "Target user: ${TARGET_USER} (${TARGET_HOME})"

    step "Memory protection packages"
    install_pkg_section "$SYS_APPS_FILE" memory --no-weak-deps

    step "Protect desktop session with uresourced (MemoryLow=${MEMORY_LOW})"
    if [[ -f $URESOURCED_CONF ]]; then
        set_uresourced_config
    elif [[ $DRY_RUN == 1 ]]; then
        warn "[dry-run] ${URESOURCED_CONF} not present yet; would configure it after uresourced is installed."
        _log_write "DRYRUN configure ${URESOURCED_CONF} after package install"
    else
        die "Missing ${URESOURCED_CONF}; is uresourced installed?"
    fi
    enable_service_now uresourced
    if [[ $DRY_RUN == 1 ]]; then
        info "[dry-run] would restart uresourced to apply configuration"
        _log_write "DRYRUN systemctl restart uresourced"
    else
        run systemctl restart uresourced
    fi
    reload_user_manager
    show_memory_low

    step "${SWAP_SIZE} Btrfs disk-swap fallback (priority ${SWAP_PRIORITY})"
    ensure_btrfs_layout
    ensure_swap_subvolume
    ensure_swapfile
    ensure_fstab_entry
    activate_swapfile

    step "Summary / intentionally unchanged policy"
    info "zram remains primary swap (no zram config changes)."
    info "systemd-oomd remains the OOM policy (earlyoom not installed)."
    info "tuned/PPD, vm.swappiness, page-cluster, watermark, dirty_*, overcommit left unchanged."
    if command -v systemctl &>/dev/null && systemctl is-active --quiet systemd-oomd 2>/dev/null; then
        ok "systemd-oomd is active (unchanged)."
    fi
    if command -v tuned-adm &>/dev/null; then
        info "tuned active profile (unchanged): $(tuned-adm active 2>/dev/null | sed -n 's/^Current active profile: //p' | head -1 || echo '?')"
    fi

    stage_done "Stage 12 complete — memory protection + swap fallback"
    info "If session.slice MemoryLow is still pending, log out and back in (or reboot) to apply it."
    info "Check anytime with: sudo ${SCRIPTS_DIR}/99-verify.sh"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
