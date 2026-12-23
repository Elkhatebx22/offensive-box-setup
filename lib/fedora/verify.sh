#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/verify.sh — shared PASS/FAIL/WARN check framework for 99-verify scripts
#  (sourced by lib/fedora/common.sh).
# =============================================================================

PASS="${PASS:-0}"
FAIL="${FAIL:-0}"
WARN_N="${WARN_N:-0}"

verify_init() {
    PASS=0
    FAIL=0
    WARN_N=0
}

check() {
    local desc=$1
    shift
    if "$@" &>/dev/null; then
        ok "$desc"
        PASS=$((PASS + 1))
    else
        err "$desc"
        FAIL=$((FAIL + 1))
    fi
}

soft_check() {
    local desc=$1
    shift
    if "$@" &>/dev/null; then
        ok "$desc"
        PASS=$((PASS + 1))
    else
        warn "$desc (not critical)"
        WARN_N=$((WARN_N + 1))
    fi
}
