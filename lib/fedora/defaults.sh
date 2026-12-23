#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/defaults.sh — shared defaults used by both installer stages and
#  verification scripts (sourced by lib/fedora/common.sh).
# =============================================================================

# Memory protection / swap fallback (12-memory.sh and 99-verify.sh).
URESOURCED_CONF="${URESOURCED_CONF:-/etc/uresourced.conf}"
MEMORY_LOW="${MEMORY_LOW:-1G}"
MEMORY_LOW_BYTES="${MEMORY_LOW_BYTES:-$((1024 * 1024 * 1024))}"
SWAP_SUBVOL="${SWAP_SUBVOL:-/var/swap}"
SWAPFILE="${SWAPFILE:-$SWAP_SUBVOL/swapfile}"
SWAP_SIZE="${SWAP_SIZE:-8G}"
SWAP_SIZE_BYTES="${SWAP_SIZE_BYTES:-$((8 * 1024 * 1024 * 1024))}"
SWAP_HEADROOM_BYTES="${SWAP_HEADROOM_BYTES:-$((512 * 1024 * 1024))}"
SWAP_PRIORITY="${SWAP_PRIORITY:-10}"
# shellcheck disable=SC2034  # read by 12-memory.sh via common.sh
FSTAB_ENTRY="${SWAPFILE} none swap defaults,pri=${SWAP_PRIORITY} 0 0"
