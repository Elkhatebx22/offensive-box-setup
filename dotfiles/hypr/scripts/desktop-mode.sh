#!/usr/bin/env bash
# Toggle DMS desktop overlays on Hyprland (clean fullscreen-like desktop vs normal).
#
#   clean  - hide the DMS bar, dock and screen corners; keep borderless gap-free tiling
#   normal - show the DMS bar, dock and screen corners again (borderless tiling stays)
#   toggle - flip between clean and normal
#   status - print the current state
#
# DMS watches ~/.config/dms/settings.json, so changes are applied without a
# restart. Override the path with DMS_SETTINGS_FILE for testing/portability.
set -euo pipefail

MODE="${1:-status}"
SETTINGS_FILE="${DMS_SETTINGS_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/dms/settings.json}"

if ! command -v python3 >/dev/null 2>&1; then
    echo "desktop-mode: python3 is required" >&2
    exit 1
fi

python3 - "$SETTINGS_FILE" "$MODE" <<'PY'
import json
import os
import subprocess
import sys
import tempfile

path, mode = sys.argv[1], sys.argv[2]
valid_modes = ("clean", "normal", "toggle", "status")
if mode not in valid_modes:
    raise SystemExit(f"usage: desktop-mode.sh [{'|'.join(valid_modes)}]")


def load_settings():
    if os.path.islink(path):
        real = os.path.realpath(path)
    else:
        real = path
    try:
        with open(real, encoding="utf-8") as fh:
            raw = fh.read().strip()
        data = json.loads(raw) if raw else {}
        if not isinstance(data, dict):
            raise SystemExit(f"desktop-mode: {real} is not a JSON object")
        return real, data
    except FileNotFoundError:
        # If DMS is already running, use its live settings as the base.
        try:
            out = subprocess.run(
                ["dms", "ipc", "call", "settings", "dump"],
                capture_output=True,
                text=True,
                timeout=3,
                check=False,
            )
            if out.returncode == 0:
                data = json.loads(out.stdout)
                if isinstance(data, dict) and data.get("barConfigs"):
                    return real, data
        except (OSError, subprocess.SubprocessError, ValueError):
            pass
        return real, {}


def find_bar(data):
    bars = data.get("barConfigs") or []
    for bar in bars:
        if isinstance(bar, dict) and bar.get("id") == "default":
            return bar
    for bar in bars:
        if isinstance(bar, dict):
            return bar
    return None


def find_dock(data):
    docks = data.get("dockConfigs") or []
    for dock in docks:
        if isinstance(dock, dict) and dock.get("id") == "dock":
            return dock
    for dock in docks:
        if isinstance(dock, dict):
            return dock
    return None


def current_state(data):
    bar = find_bar(data)
    dock = find_dock(data)
    bar_visible = bool(
        bar
        and bar.get("enabled") is not False
        and bar.get("visible") is not False
    )
    dock_visible = bool(dock and dock.get("enabled") is not False)
    corners = bool(data.get("screenCornersEnabled", True))
    return bar, dock, bar_visible, dock_visible, corners


def apply_mode(data, clean):
    bar, dock, _, _, _ = current_state(data)

    if bar is not None:
        bar["enabled"] = not clean
        bar["visible"] = not clean
        bar["autoHide"] = False
    if dock is not None:
        dock["enabled"] = not clean

    data["screenCornersEnabled"] = not clean
    data["screenCornersOverFullscreen"] = False

    if clean:
        data["hyprlandLayoutGapsOverride"] = 0
        data["hyprlandLayoutGapsOutOverride"] = 0
        data["hyprlandLayoutBorderSize"] = 0
        data["hyprlandLayoutRadiusOverride"] = 0

    return bar is not None, dock is not None


def write_settings(real_path, data):
    directory = os.path.dirname(real_path) or "."
    os.makedirs(directory, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".settings.", suffix=".tmp", dir=directory)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, indent=2)
            fh.write("\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, real_path)
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise


real_path, data = load_settings()
bar, dock, bar_visible, dock_visible, corners = current_state(data)

if mode == "status":
    label = "normal" if (bar_visible and dock_visible and corners) else "clean"
    print(
        f"mode={label} bar={'visible' if bar_visible else 'hidden'} "
        f"dock={'visible' if dock_visible else 'hidden'} "
        f"corners={'on' if corners else 'off'} settings={real_path}"
    )
    raise SystemExit(0)

if mode == "toggle":
    clean = bar_visible and dock_visible and corners
else:
    clean = mode == "clean"

if not data and not clean:
    raise SystemExit(f"desktop-mode: {real_path} not found; nothing to restore")

had_bar, had_dock = apply_mode(data, clean)
write_settings(real_path, data)

if clean and (not had_bar or not had_dock):
    missing = []
    if not had_bar:
        missing.append("bar")
    if not had_dock:
        missing.append("dock")
    print(
        "desktop-mode: saved layout/corner overrides, but no "
        + "/".join(missing)
        + " config was present yet; run this script again once DMS has started",
        file=sys.stderr,
    )
    raise SystemExit(1)

print(f"desktop-mode: {'clean' if clean else 'normal'} applied ({real_path})")
PY
