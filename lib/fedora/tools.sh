#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/tools.sh — small shared tool-state helpers (sourced by lib/fedora/common.sh).
# =============================================================================

vencord_patched() {
    # vencord_patched <home>
    local home=$1 dir
    [[ -n $home && -f "$home/.config/Vencord/dist/patcher.js" ]] || return 1
    for dir in \
        "$home"/.config/discord/app-*/resources \
        "$home"/.config/discord/resources \
        "$home"/.config/discordcanary/app-*/resources \
        "$home"/.config/discordcanary/resources \
        "$home"/.config/discordptb/app-*/resources \
        "$home"/.config/discordptb/resources; do
        [[ -f "$dir/_app.asar" && -f "$dir/app.asar" ]] || continue
        grep -aq 'Vencord' "$dir/app.asar" && return 0
    done
    return 1
}
