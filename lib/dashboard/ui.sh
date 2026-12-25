#!/usr/bin/env bash
# =============================================================================
#  lib/dashboard/ui.sh — terminal styling and interactive UI helpers for
#  dashboard.sh (sourced; requires ROOT_DIR for short_display_path).
# =============================================================================
# shellcheck shell=bash
# shellcheck disable=SC2034  # UI colors/state are shared with dashboard.sh and scan.sh

UI_TTY=0
if [[ -t 0 && -t 1 && ${TERM:-dumb} != dumb ]]; then
    UI_TTY=1
fi

if (( UI_TTY )) && [[ -z ${NO_COLOR:-} ]]; then
    C_RESET=$'\e[0m'
    C_BOLD=$'\e[1m'
    C_DIM=$'\e[2m'
    C_RED=$'\e[1;31m'
    C_GREEN=$'\e[1;32m'
    C_YEL=$'\e[1;33m'
    C_BLUE=$'\e[1;34m'
    C_MAGENTA=$'\e[1;35m'
    C_CYAN=$'\e[1;36m'
    # Bright white on a fixed dark-purple 256-color background. ANSI blue
    # (44) is remapped to light lavender in some themes, making white menu
    # text unreadable (~1.4:1 contrast).
    C_SELECTED=$'\e[1;97;48;5;54m'
elif (( UI_TTY )); then
    C_RESET='' C_BOLD='' C_DIM='' C_RED='' C_GREEN='' C_YEL=''
    C_BLUE='' C_MAGENTA='' C_CYAN=''
    C_SELECTED=$'\e[7m'
else
    C_RESET='' C_BOLD='' C_DIM='' C_RED='' C_GREEN='' C_YEL=''
    C_BLUE='' C_MAGENTA='' C_CYAN='' C_SELECTED=''
fi

case ${LC_ALL:-${LC_CTYPE:-${LANG:-}}} in
    *[Uu][Tt][Ff]*)
        UI_UNICODE=1
        UI_RULE_CHAR='─'
        UI_CURSOR_GLYPH='❯'
        UI_ELLIPSIS='…'
        UI_SECTION_GLYPH='▸'
        UI_OK_GLYPH='✓'
        UI_FAIL_GLYPH='✗'
        UI_BACK_LABEL='← Back'
        UI_MARK_OK='●'
        UI_MARK_WARN='▲'
        UI_MARK_FAIL='✗'
        UI_MARK_INFO='○'
        UI_SCROLL_UP='↑'
        UI_SCROLL_DOWN='↓'
        ;;
    *)
        UI_UNICODE=0
        UI_RULE_CHAR='-'
        UI_CURSOR_GLYPH='>'
        UI_ELLIPSIS='...'
        UI_SECTION_GLYPH='>'
        UI_OK_GLYPH='OK'
        UI_FAIL_GLYPH='FAIL'
        UI_BACK_LABEL='<- Back'
        UI_MARK_OK='+'
        UI_MARK_WARN='!'
        UI_MARK_FAIL='x'
        UI_MARK_INFO='-'
        UI_SCROLL_UP='^'
        UI_SCROLL_DOWN='v'
        ;;
esac

UI_FULLSCREEN=0
UI_CURSOR_HIDDEN=0
MENU_SELECTION=-1
UI_MENU_TITLE=""
UI_MENU_ITEMS=()
UI_MENU_SELECTED=0
UI_MENU_SCROLL=0
UI_MENU_LINES=0
UI_MENU_TOP=6

ui_hide_cursor() {
    if (( UI_TTY )) && (( UI_CURSOR_HIDDEN == 0 )); then
        printf '\e[?25l'
        UI_CURSOR_HIDDEN=1
    fi
}

ui_show_cursor() {
    if (( UI_CURSOR_HIDDEN == 1 )); then
        printf '\e[?25h'
        UI_CURSOR_HIDDEN=0
    fi
}

ui_enter_fullscreen() {
    if (( UI_TTY )) && (( UI_FULLSCREEN == 0 )); then
        printf '\e[?1049h\e[H\e[2J'
        UI_FULLSCREEN=1
    fi
}

ui_leave_fullscreen() {
    if (( UI_FULLSCREEN == 1 )); then
        printf '\e[?1049l'
        UI_FULLSCREEN=0
    fi
}

ui_restore_term() {
    ui_show_cursor
    ui_leave_fullscreen
}

ui_clear_screen() {
    if (( UI_TTY )); then
        printf '\e[H\e[2J'
    fi
}

ui_term_width() {
    local width=${COLUMNS:-80}
    if [[ ! $width =~ ^[0-9]+$ ]] || (( width < 20 )); then
        width=80
    fi
    if (( width > 120 )); then
        width=120
    fi
    printf '%s' "$width"
}

ui_term_height() {
    local height=${LINES:-24}
    if [[ ! $height =~ ^[0-9]+$ ]] || (( height < 10 )); then
        height=24
    fi
    printf '%s' "$height"
}

ui_rule() {
    local color=${1:-$C_DIM}
    local width=${2:-$(ui_term_width)}
    local i
    printf '%s' "$color"
    for ((i = 0; i < width; i++)); do
        printf '%s' "$UI_RULE_CHAR"
    done
    printf '%s\n' "$C_RESET"
}

ui_header() {
    local title=$1 subtitle=${2:-}
    local width title_text subtitle_text used room
    width=$(ui_term_width)
    title_text=$(ui_truncate "$title" $((width - 4)))
    printf '  %s%s%s' "$C_BOLD$C_CYAN" "$title_text" "$C_RESET"
    if [[ -n $subtitle ]]; then
        used=$((2 + ${#title_text} + 2))
        room=$((width - used))
        if (( room >= 8 )); then
            subtitle_text=$(ui_truncate "$subtitle" "$room")
            printf '  %s%s%s' "$C_DIM" "$subtitle_text" "$C_RESET"
        fi
    fi
    printf '\n'
    ui_rule "$C_CYAN" "$width"
}

# ui_compact_header <title> <mark> <color> <detail> — one-line dashboard header.
ui_compact_header() {
    local title=$1 mark=$2 color=$3 detail=$4 width max
    width=$(ui_term_width)
    max=$((width - 2 - ${#title} - 2 - 2))
    (( max < 1 )) && max=1
    printf '  %s%s%s  %s%s%s %s%s%s\n' \
        "$C_BOLD$C_CYAN" "$title" "$C_RESET" \
        "$color" "$mark" "$C_RESET" \
        "$C_DIM" "$(ui_truncate "$detail" "$max")" "$C_RESET"
}

ui_prompt() {
    local prompt=$1 default=${2:-} secret=${3:-} reply=""
    ui_show_cursor
    if [[ -n $default ]]; then
        printf '%s%s%s [%s]: ' "$C_BOLD$C_YEL" "$prompt" "$C_RESET" "$default" >&2
    else
        printf '%s%s%s: ' "$C_BOLD$C_YEL" "$prompt" "$C_RESET" >&2
    fi
    if [[ $secret == secret ]]; then
        if ! IFS= read -rs reply; then
            printf '\n' >&2
            return 1
        fi
        printf '\n' >&2
    else
        if ! IFS= read -r reply; then
            printf '\n' >&2
            return 1
        fi
        reply=${reply#"${reply%%[![:space:]]*}"}
        reply=${reply%"${reply##*[![:space:]]}"}
        [[ -n $reply ]] || reply=$default
    fi
    printf '%s' "$reply"
}

ui_section() {
    printf '\n  %s%s %s%s\n' "$C_BOLD$C_CYAN" "$UI_SECTION_GLYPH" "${1:-}" "$C_RESET"
}

ui_kv() {
    local label=$1 value=$2 color=${3:-$C_RESET}
    printf '  %s%-9s%s   %s%s%s\n' "$C_CYAN" "$label" "$C_RESET" "$color" "$value" "$C_RESET"
}

# ui_health <mark> <color> <label> <detail> [suffix] — status row; suffix is
# rendered dim when it fits beside detail.
ui_health() {
    local mark=$1 color=$2 label=$3 detail=$4 suffix=${5:-} width max combined
    width=$(ui_term_width)
    max=$((width - 15))
    combined=$detail
    if [[ -n $suffix ]]; then
        combined+=" · $suffix"
        if (( ${#combined} > max )); then
            detail=$(ui_truncate "$combined" "$max")
            suffix=""
        fi
    else
        detail=$(ui_truncate "$detail" "$max")
    fi
    printf '  %s%s%s %s%-9s%s %s' \
        "$color" "$mark" "$C_RESET" "$C_BOLD" "$label" "$C_RESET" "$detail"
    if [[ -n $suffix ]]; then
        printf '%s · %s%s' "$C_DIM" "$suffix" "$C_RESET"
    fi
    printf '\n'
}

ui_notice() {
    local text=$1 color=${2:-$C_DIM} width
    width=$(ui_term_width)
    printf '  %s%s%s\n' "$color" "$(ui_truncate "$text" $((width - 2)))" "$C_RESET"
}

ui_note() {
    local text=$1 width
    width=$(ui_term_width)
    printf '  %s%s%s\n' "$C_DIM" "$(ui_truncate "$text" $((width - 2)))" "$C_RESET"
}

ui_truncate() {
    local text=$1 width=${2:-78} ellipsis_len=${#UI_ELLIPSIS}
    if (( width <= 0 )); then
        return 0
    fi
    if (( ${#text} <= width )); then
        printf '%s' "$text"
        return 0
    fi
    if (( width <= ellipsis_len )); then
        printf '%s' "${text:0:width}"
        return 0
    fi
    printf '%s%s' "${text:0:width-ellipsis_len}" "$UI_ELLIPSIS"
}

ui_menu_render() {
    local i item label desc num_text prefix max_label=0 width height
    local menu_count=${#UI_MENU_ITEMS[@]}
    local num_width=${#menu_count}
    local can_show_desc=0 desc_width=0 prefix_len label_padded padding plain_row
    local cursor_col max_rows page_size start end hidden_up=0 hidden_down=0
    width=$(ui_term_width)
    height=$(ui_term_height)
    UI_MENU_LINES=0

    printf '\r\e[2K\n'
    printf '\r\e[2K  %s%s%s\n' "$C_BOLD$C_CYAN" \
        "$(ui_truncate "$UI_MENU_TITLE" $((width - 4)))" "$C_RESET"
    ui_rule "$C_DIM" "$width"

    for ((i = 0; i < ${#UI_MENU_ITEMS[@]}; i++)); do
        item=${UI_MENU_ITEMS[$i]}
        if [[ $item == *'|'* ]]; then
            label=${item%%|*}
        else
            label=$item
        fi
        (( ${#label} > max_label )) && max_label=${#label}
    done
    (( max_label > 30 )) && max_label=30
    prefix_len=$((6 + num_width))
    if (( width >= prefix_len + max_label + 3 + 12 )); then
        can_show_desc=1
        desc_width=$((width - prefix_len - max_label - 3))
    fi

    max_rows=$((height - UI_MENU_TOP - 5))
    (( max_rows < 4 )) && max_rows=4
    if (( ${#UI_MENU_ITEMS[@]} <= max_rows )); then
        page_size=${#UI_MENU_ITEMS[@]}
    else
        page_size=$((max_rows - 2))
        (( page_size < 3 )) && page_size=3
        if (( UI_MENU_SELECTED < UI_MENU_SCROLL )); then
            UI_MENU_SCROLL=$UI_MENU_SELECTED
        elif (( UI_MENU_SELECTED >= UI_MENU_SCROLL + page_size )); then
            UI_MENU_SCROLL=$((UI_MENU_SELECTED - page_size + 1))
        fi
        (( UI_MENU_SCROLL > ${#UI_MENU_ITEMS[@]} - page_size )) \
            && UI_MENU_SCROLL=$(( ${#UI_MENU_ITEMS[@]} - page_size ))
        (( UI_MENU_SCROLL < 0 )) && UI_MENU_SCROLL=0
    fi

    start=$UI_MENU_SCROLL
    if (( ${#UI_MENU_ITEMS[@]} > page_size )); then
        end=$((start + page_size))
        (( end > ${#UI_MENU_ITEMS[@]} )) && end=${#UI_MENU_ITEMS[@]}
        (( start > 0 )) && hidden_up=1
        (( end < ${#UI_MENU_ITEMS[@]} )) && hidden_down=1
    else
        start=0
        end=${#UI_MENU_ITEMS[@]}
    fi

    if (( hidden_up )); then
        printf '\r\e[2K  %s%s %d more above%s\n' \
            "$C_DIM" "$UI_SCROLL_UP" "$start" "$C_RESET"
    fi

    for ((i = start; i < end; i++)); do
        item=${UI_MENU_ITEMS[$i]}
        label=$item
        desc=""
        if [[ $item == *'|'* ]]; then
            label=${item%%|*}
            desc=${item#*|}
        fi
        label=$(ui_truncate "$label" "$max_label")
        printf -v num_text '%*s' "$num_width" "$((i + 1))"
        printf -v label_padded '%-*s' "$max_label" "$label"

        if (( i == UI_MENU_SELECTED )); then
            cursor_col="$UI_CURSOR_GLYPH "
            plain_row="  ${cursor_col}${num_text}  ${label_padded}"
            if (( can_show_desc )) && [[ -n $desc ]]; then
                plain_row+="  $(ui_truncate "$desc" "$desc_width")"
            fi
            if (( ${#plain_row} < width - 1 )); then
                printf -v padding '%*s' $((width - 1 - ${#plain_row})) ''
                plain_row+=$padding
            fi
            printf '\r\e[2K%s%s%s\n' "$C_SELECTED" "$plain_row" "$C_RESET"
        else
            prefix="    ${num_text}  "
            printf '\r\e[2K%s%s%s%s%s%s' \
                "$C_DIM" "$prefix" "$C_RESET" "$C_BOLD" "$label_padded" "$C_RESET"
            if (( can_show_desc )) && [[ -n $desc ]]; then
                printf '  %s%s%s' "$C_DIM" "$(ui_truncate "$desc" "$desc_width")" "$C_RESET"
            fi
            printf '\n'
        fi
    done

    if (( hidden_down )); then
        printf '\r\e[2K  %s%s %d more below%s\n' \
            "$C_DIM" "$UI_SCROLL_DOWN" "$(( ${#UI_MENU_ITEMS[@]} - end ))" "$C_RESET"
    fi

    if (( ${#UI_MENU_ITEMS[@]} <= 9 )); then
        if (( UI_UNICODE )); then
            hint="  Move: ↑/↓ or j/k  ·  Choose: Enter or 1-${#UI_MENU_ITEMS[@]}  ·  Go back: q/Esc"
        else
            hint="  Move: Up/Down or j/k - Choose: Enter or 1-${#UI_MENU_ITEMS[@]} - Go back: q/Esc"
        fi
    else
        if (( UI_UNICODE )); then
            hint="  Move: ↑/↓ or j/k/PgUp/PgDn  ·  Choose: Enter  ·  Go back: q/Esc"
        else
            hint="  Move: Up/Down or j/k/PgUp/PgDn - Choose: Enter - Go back: q/Esc"
        fi
    fi
    hint=$(ui_truncate "$hint" $((width - 2)))
    printf '\r\e[2K%s%s%s\n' "$C_DIM" "$hint" "$C_RESET"
    UI_MENU_LINES=$((end - start + 4 + hidden_up + hidden_down))
}

ui_menu_clear_block() {
    local i
    (( UI_MENU_LINES > 0 )) || return 0
    printf '\e[%dA' "$UI_MENU_LINES"
    for ((i = 0; i < UI_MENU_LINES; i++)); do
        printf '\r\e[2K'
        if (( i + 1 < UI_MENU_LINES )); then
            printf '\n'
        fi
    done
    if (( UI_MENU_LINES > 1 )); then
        printf '\e[%dA' $((UI_MENU_LINES - 1))
    fi
    printf '\r'
    UI_MENU_LINES=0
}

# ui_menu_select <title> <item>... — cursor/keyboard menu.
# Items may be "label|description". Sets MENU_SELECTION (0-based index) and
# returns 0 on select, 1 on back/EOF. Non-TTY input uses a numbered prompt.
ui_menu_select() {
    local title=$1
    shift
    local -a items=("$@")
    local count=${#items[@]}
    MENU_SELECTION=-1
    (( count > 0 )) || return 1

    if (( UI_TTY == 0 )); then
        local choice i item label desc
        printf '\n%s%s%s\n' "$C_BOLD$C_CYAN" "$title" "$C_RESET"
        for ((i = 0; i < count; i++)); do
            item=${items[$i]}
            label=$item
            desc=""
            if [[ $item == *'|'* ]]; then
                label=${item%%|*}
                desc=${item#*|}
            fi
            if [[ -n $desc ]]; then
                printf ' %2d) %s  -  %s\n' "$((i + 1))" "$label" "$desc"
            else
                printf ' %2d) %s\n' "$((i + 1))" "$label"
            fi
        done
        while true; do
            printf '%sEnter a number [1-%d, 0=go back]: %s' "$C_DIM" "$count" "$C_RESET"
            if ! IFS= read -r choice; then
                printf '\n'
                return 1
            fi
            if [[ ! -t 0 ]]; then
                printf '\n'
            fi
            choice=${choice#"${choice%%[![:space:]]*}"}
            choice=${choice%"${choice##*[![:space:]]}"}
            case $choice in
                0|b|B|q|Q|"") return 1 ;;
            esac
            if [[ $choice =~ ^[0-9]{1,4}$ ]]; then
                choice=$((10#$choice))
                if (( choice >= 1 && choice <= count )); then
                    MENU_SELECTION=$((choice - 1))
                    return 0
                fi
            fi
            printf 'Please enter a number from 1 to %d, or 0 to go back.\n' "$count"
        done
    fi

    UI_MENU_TITLE=$title
    UI_MENU_ITEMS=("${items[@]}")
    UI_MENU_SELECTED=0
    UI_MENU_SCROLL=0
    UI_MENU_LINES=0

    local key key2 key3 delta=0 redraw=0 step
    ui_hide_cursor
    ui_menu_render
    while true; do
        delta=0
        redraw=0
        if ! IFS= read -rsn1 key; then
            ui_menu_clear_block
            ui_show_cursor
            return 1
        fi
        case $key in
            [1-9])
                if (( key <= count )); then
                    ui_menu_clear_block
                    ui_show_cursor
                    MENU_SELECTION=$((key - 1))
                    return 0
                fi
                ;;
            k|K)
                delta=-1
                ;;
            j|J)
                delta=1
                ;;
            g)
                UI_MENU_SELECTED=0
                redraw=1
                ;;
            G)
                UI_MENU_SELECTED=$((count - 1))
                redraw=1
                ;;
            ''|$'\r'|$'\n')
                ui_menu_clear_block
                ui_show_cursor
                MENU_SELECTION=$UI_MENU_SELECTED
                return 0
                ;;
            q|Q)
                ui_menu_clear_block
                ui_show_cursor
                MENU_SELECTION=-1
                return 1
                ;;
            $'\e')
                if IFS= read -rsn1 -t 0.08 key2; then
                    case $key2 in
                        '[')
                            if IFS= read -rsn1 -t 0.08 key3; then
                                case $key3 in
                                    A) delta=-1 ;;
                                    B) delta=1 ;;
                                    H) UI_MENU_SELECTED=0; redraw=1 ;;
                                    F) UI_MENU_SELECTED=$((count - 1)); redraw=1 ;;
                                    1|7)
                                        IFS= read -rsn1 -t 0.08 _ || true
                                        UI_MENU_SELECTED=0
                                        redraw=1
                                        ;;
                                    4|8)
                                        IFS= read -rsn1 -t 0.08 _ || true
                                        UI_MENU_SELECTED=$((count - 1))
                                        redraw=1
                                        ;;
                                    5)
                                        IFS= read -rsn1 -t 0.08 _ || true
                                        delta=-5
                                        ;;
                                    6)
                                        IFS= read -rsn1 -t 0.08 _ || true
                                        delta=5
                                        ;;
                                esac
                            fi
                            ;;
                        'O')
                            if IFS= read -rsn1 -t 0.08 key3; then
                                case $key3 in
                                    A) delta=-1 ;;
                                    B) delta=1 ;;
                                    H) UI_MENU_SELECTED=0; redraw=1 ;;
                                    F) UI_MENU_SELECTED=$((count - 1)); redraw=1 ;;
                                esac
                            fi
                            ;;
                        A) delta=-1 ;;
                        B) delta=1 ;;
                    esac
                else
                    ui_menu_clear_block
                    ui_show_cursor
                    MENU_SELECTION=-1
                    return 1
                fi
                ;;
        esac
        if (( delta < 0 )); then
            for ((step = 0; step < -delta; step++)); do
                if (( UI_MENU_SELECTED > 0 )); then
                    UI_MENU_SELECTED=$((UI_MENU_SELECTED - 1))
                else
                    UI_MENU_SELECTED=$((count - 1))
                fi
            done
            redraw=1
        elif (( delta > 0 )); then
            for ((step = 0; step < delta; step++)); do
                if (( UI_MENU_SELECTED < count - 1 )); then
                    UI_MENU_SELECTED=$((UI_MENU_SELECTED + 1))
                else
                    UI_MENU_SELECTED=0
                fi
            done
            redraw=1
        fi
        if (( redraw )); then
            printf '\e[%dA' "$UI_MENU_LINES"
            ui_menu_render
        fi
    done
}

find_target_user() {
    local user=""
    if [[ -n ${SUDO_USER:-} && ${SUDO_USER} != root ]] && id -u "$SUDO_USER" >/dev/null 2>&1; then
        user=$SUDO_USER
    elif [[ ${EUID:-$(id -u)} -ne 0 ]]; then
        user=$(id -un)
    else
        user=$(awk -F: '$3 >= 1000 && $3 < 60000 && $7 !~ /(nologin|false)$/ { print $1; exit }' /etc/passwd)
    fi
    [[ -n $user ]] || return 1
    printf '%s' "$user"
}

short_display_path() {
    local path=$1
    if [[ $path == "$ROOT_DIR"/* ]]; then
        printf '%s' "${path#"$ROOT_DIR"/}"
    else
        printf '%s' "$path"
    fi
}

print_capped_items() {
    local heading=$1 limit=$2
    shift 2
    local -a items=("$@")
    (( ${#items[@]} > 0 )) || return 0
    printf '  %s%s%s\n' "$C_YEL" "$heading" "$C_RESET"
    local i
    for ((i = 0; i < ${#items[@]} && i < limit; i++)); do
        printf '    %s- %s%s\n' "$C_DIM" "${items[$i]}" "$C_RESET"
    done
    if (( ${#items[@]} > limit )); then
        printf '    %s... and %d more%s\n' "$C_DIM" "$(( ${#items[@]} - limit ))" "$C_RESET"
    fi
}

pause_return() {
    ui_show_cursor
    if [[ -t 0 ]]; then
        printf '\n%sPress Enter to return to the menu...%s' "$C_DIM" "$C_RESET"
        local _
        IFS= read -r _ || true
    else
        printf '\n'
    fi
}

confirm_action() {
    local prompt=$1 reply=""
    ui_show_cursor
    printf '%s%s%s Type y to confirm [y/N]: ' "$C_BOLD$C_YEL" "$prompt" "$C_RESET"
    if ! IFS= read -r reply; then
        printf '\n'
        return 1
    fi
    if [[ ! -t 0 ]]; then
        printf '\n'
    fi
    reply=${reply#"${reply%%[![:space:]]*}"}
    reply=${reply%"${reply##*[![:space:]]}"}
    [[ $reply =~ ^[Yy]([Ee][Ss])?$ ]]
}

ui_begin_action() {
    local title=$1
    ui_show_cursor
    ui_leave_fullscreen
    printf '\n%s%s %s%s\n' "$C_BOLD$C_CYAN" "$UI_SECTION_GLYPH" "$title" "$C_RESET"
    ui_rule "$C_CYAN"
}

run_cmd_interactive() {
    local rc=0
    ui_show_cursor
    "$@" || rc=$?
    if (( rc == 0 )); then
        printf '\n%s%s Finished successfully.%s\n' \
            "$C_GREEN" "$UI_OK_GLYPH" "$C_RESET"
    else
        printf '\n%s%s Failed with exit code %d. Read the messages above, fix the issue, then try again.%s\n' \
            "$C_RED" "$UI_FAIL_GLYPH" "$rc" "$C_RESET" >&2
    fi
    return "$rc"
}
