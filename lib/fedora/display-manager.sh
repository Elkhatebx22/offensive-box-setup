#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/display-manager.sh — greetd/SDDM config and display-manager switching
#  shared by hyprland-dms.sh and switch-login.sh (sourced by lib/fedora/common.sh).
# =============================================================================

write_greetd_dms_config() {
    write_file_backup /etc/greetd/config.toml <<'EOF'
[terminal]
# The VT to run the greeter on. Can be "next", "current" or a number
# designating the VT.
vt = 1

# The default session, also known as the greeter.
[default_session]
command = "/usr/bin/dms-greeter --command hyprland --cache-dir /var/cache/dms-greeter"
user = "greeter"
EOF
}

write_sddm_wayland_config() {
    write_file_backup /etc/sddm.conf.d/10-wayland.conf <<'EOF'
[General]
DisplayServer=wayland

[Users]
RememberLastSession=true
RememberLastUser=true
EOF
}

ensure_greetd_dms_config() {
    if [[ ! -f /etc/greetd/config.toml ]] \
        || ! grep -q 'dms-greeter' /etc/greetd/config.toml; then
        step "Writing greetd + DMS greeter config"
        write_greetd_dms_config
    else
        info "greetd config already uses dms-greeter: /etc/greetd/config.toml"
    fi
}

ensure_sddm_wayland_config() {
    if [[ ! -f /etc/sddm.conf.d/10-wayland.conf ]] \
        || ! grep -q '^DisplayServer=wayland' /etc/sddm.conf.d/10-wayland.conf; then
        step "Writing SDDM Wayland config"
        write_sddm_wayland_config
    else
        info "SDDM Wayland config already present: /etc/sddm.conf.d/10-wayland.conf"
    fi
}

current_display_manager() {
    local link=/etc/systemd/system/display-manager.service
    if [[ -L $link ]]; then
        readlink -f "$link" | grep -oE '[^/]+\.service$' || echo "(unknown)"
    else
        echo "(none)"
    fi
}

display_manager_unit() {
    local dm=$1 unit
    unit="/usr/lib/systemd/system/${dm}.service"
    [[ -f $unit ]] || unit="/etc/systemd/system/${dm}.service"
    [[ -f $unit ]] || return 1
    printf '%s\n' "$unit"
}

set_display_manager() {
    # set_display_manager <gdm|greetd|sddm> — disables the other installed DMs,
    # enables the selected unit, and points display-manager.service at it.
    local target=$1 unit dm
    unit=$(display_manager_unit "$target") \
        || die "Unit file for ${target} not found."
    for dm in gdm greetd sddm; do
        [[ $dm == "$target" ]] && continue
        if pkg_installed "$dm"; then
            run_try systemctl disable "$dm"
        fi
    done
    run systemctl enable "$target"
    if (( DRY_RUN )); then
        info "[dry-run] would link /etc/systemd/system/display-manager.service -> ${unit##*/}"
    else
        assert_not_symlink_path /etc/systemd/system
        ln -sfn "$unit" /etc/systemd/system/display-manager.service
    fi
    run systemctl daemon-reload
}
