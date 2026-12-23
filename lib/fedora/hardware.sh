#!/usr/bin/env bash
# =============================================================================
#  lib/fedora/hardware.sh — shared GPU / DRM / NVIDIA detection helpers (sourced by
#  lib/fedora/common.sh). Never loads modules or changes hardware state.
# =============================================================================

gpu_lspci_lines() {
    lspci -nn 2>/dev/null | grep -Ei 'vga|3d|display' || true
}

gpu_summary() {
    # First display controller line (empty string when lspci is unavailable).
    local line
    line=$(gpu_lspci_lines | head -1 || true)
    printf '%s\n' "$line"
}

gpu_line_has_nvidia() {
    # gpu_line_has_nvidia <lspci-line> — match by PCI vendor id or name.
    local line=${1:-}
    [[ $line =~ 10de: ]] || grep -qi 'nvidia' <<< "$line"
}

has_nvidia_gpu() {
    gpu_lspci_lines | grep -qi '10de:'
}

nvidia_module_loaded() {
    lsmod 2>/dev/null | grep -q '^nvidia '
}

nvidia_smi_works() {
    command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi >/dev/null 2>&1
}

drm_render_node_present() {
    compgen -G '/dev/dri/renderD*' >/dev/null 2>&1
}
