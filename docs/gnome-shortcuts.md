# GNOME Shortcuts Cheat Sheet

Effective shortcuts for the **Fedora 45 GNOME Shell 51.2** workstation setup in
this repo. These are GNOME session shortcuts configured by
[`scripts/fedora/09-gnome-appearance.sh`](../scripts/fedora/09-gnome-appearance.sh)
and [`scripts/fedora/11-clipboard.sh`](../scripts/fedora/11-clipboard.sh), plus
stock GNOME/Fedora bindings and installed extensions.

- **(custom)** marks a binding that differs from stock GNOME/Fedora defaults.
- **(Dash to Dock)** and **(GPaste)** mark extension/daemon bindings.
- `Super` is the **Windows/Command** key.
- Hyprland/DMS uses a different shortcut set: see
  [`hyprland-dms-guide.md`](hyprland-dms-guide.md). Terminal-specific shortcuts
  and the kitty opacity caveat are in
  [`kitty-shortcuts.md`](kitty-shortcuts.md).

## Setup-specific and extension shortcuts

The setup-specific clipboard change is that **GPaste owns `Super+V`**, and the
GNOME notification-list binding is reduced to **`Super+M`**. Stock GNOME/Fedora
maps both `Super+V` and `Super+M` to the notification list.

| Shortcut | Action |
|---|---|
| `Super+V` | Open GPaste clipboard history **(custom; GPaste)** |
| `Super+M` | Toggle the GNOME notification list/message tray **(custom: stock also uses `Super+V`)** |
| `Super+Q` | Reveal the dock and show app slot numbers for 2 seconds **(Dash to Dock)** |
| `Super+1` … `Super+0` | Activate/cycle dock app slot 1–10 using `click-action = cycle-windows` **(Dash to Dock)** |
| `Super+Ctrl+1` … `Super+Ctrl+0` | Open a new window for dock app slot 1–10 (Ctrl+click behavior) **(Dash to Dock)** |
| `Super+Shift+1` … `Super+Shift+0` | Run dock app slot 1–10 with Shift+click behavior (currently minimize) **(Dash to Dock)** |

Dock slot numbers follow the **current dock order**; press `Super+Q` to see the
current numbering. GNOME Shell also defines built-in `Super+1` … `Super+9`
application shortcuts and `Super+Ctrl+1` … `Super+Ctrl+9` new-window shortcuts;
Dash to Dock adds slot `0` (10th app) for `Super` and `Super+Ctrl`, adds the
`Super+Shift` shortcuts for all ten slots, and registers the numbered overlay.

## GNOME Shell overview and navigation

| Shortcut | Action |
|---|---|
| `Super` (tap) | Open/close the Activities overview; start typing to search |
| `Super+A` | Open the Show Applications (app grid) view |
| `Super+Alt+Up` / `Super+Alt+Down` | Shift between overview states (session, window picker, app grid) |
| `Super+Tab` or `Alt+Tab` | Switch between applications |
| `Shift+Super+Tab` or `Shift+Alt+Tab` | Reverse application switcher |
| `Super+backtick` / `Alt+backtick` (key above Tab) | Switch windows of the same application; add `Shift` for reverse |
| `Alt+Esc` | Cycle windows directly; add `Shift` for reverse |
| `Alt+F6` | Cycle windows of the current application directly; add `Shift` for reverse |
| `Ctrl+Alt+Tab` | Move keyboard focus between system controls (top bar, dash, etc.); add `Shift` for reverse |
| `Ctrl+Alt+Escape` | Cycle system controls directly; add `Shift` for reverse |
| `Alt+F2` | Open the Run Command dialog |
| `Super+S` | Toggle Quick Settings |
| `Super+N` | Focus the active notification |

## Windows and workspaces

| Shortcut | Action |
|---|---|
| `Super+Up` | Maximize the focused window |
| `Super+Down` or `Alt+F5` | Restore/unmaximize the focused window |
| `Alt+F10` | Toggle maximize state |
| `Super+Left` / `Super+Right` | Tile the window to the left/right half |
| `Super+H` | Minimize the focused window |
| `Super+D` | Show desktop (hide all normal windows) |
| `Alt+F4` | Close the focused window |
| `Alt+Space` | Open the window menu |
| `Alt+F7` | Move the window with the keyboard |
| `Alt+F8` | Resize the window with the keyboard |
| `Super+PageUp` / `Super+PageDown` | Switch workspace left/right (also `Super+Alt+Left/Right` and `Ctrl+Alt+Left/Right`) |
| `Ctrl+Alt+Up` / `Ctrl+Alt+Down` | Switch workspace above/below |
| `Super+Home` / `Super+End` | Switch to the first/last workspace |
| `Super+Shift+PageUp` / `Super+Shift+PageDown` | Move the window one workspace left/right (also `Super+Shift+Alt+Left/Right` and `Ctrl+Shift+Alt+Left/Right`) |
| `Ctrl+Shift+Alt+Up` / `Ctrl+Shift+Alt+Down` | Move the window one workspace up/down |
| `Super+Shift+Home` / `Super+Shift+End` | Move the window to the first/last workspace |
| `Super+Shift+Left/Right/Up/Down` | Move the window to the monitor in that direction |

> **Fullscreen:** GNOME has no global compositor fullscreen binding here
> (`org.gnome.desktop.wm.keybindings toggle-fullscreen` is empty). `Super+Up`
> maximizes rather than full-screens; use app-level fullscreen such as `F11` in
> kitty. Hyprland's `SUPER+F` true fullscreen is documented in the
> [Hyprland + DMS guide](hyprland-dms-guide.md).

## System and screenshots

| Shortcut | Action |
|---|---|
| `Super+Space` | Switch to the next input source (also `XF86Keyboard`) |
| `Super+Shift+Space` | Switch to the previous input source (also `Shift+XF86Keyboard`) |
| `Super+L` | Lock the screen |
| `Ctrl+Alt+Delete` | Open the logout/power dialog |
| `Super+P` | Switch monitor/display configuration (also `XF86Display`) |
| `Super+O` | Toggle automatic screen orientation (also `XF86RotationLockToggle`) |
| `Super+F1` | Open the help browser |
| `Alt+Super+S` | Toggle the screen reader |
| `Alt+Super+8` | Toggle the magnifier |
| `Alt+Super+=` / `Alt+Super+-` | Magnifier zoom in/out |
| `Print` | Open the interactive screenshot tool |
| `Shift+Print` | Take a screenshot of the entire screen |
| `Alt+Print` | Take a screenshot of a window |
| `Ctrl+Shift+Alt+R` | Open the interactive screen recording UI |

## Media and hardware keys

| Keys | Action |
|---|---|
| `XF86AudioRaiseVolume` / `XF86AudioLowerVolume` | Volume up/down (also with `Ctrl`) |
| `Shift` + volume key | Precise volume step (also with `Ctrl+Shift`) |
| `Alt` + volume key | Quiet volume step without sound effect (also with `Alt+Ctrl`) |
| `XF86AudioMute` | Mute/unmute; `Alt` + key = quiet mute |
| `XF86AudioMicMute` | Mute/unmute the microphone |
| `XF86AudioPlay` / `XF86AudioPause` | Play / pause (play also with `Ctrl`) |
| `XF86AudioNext` / `XF86AudioPrev` / `XF86AudioStop` | Next / previous / stop (next/previous also with `Ctrl`) |
| `XF86MonBrightnessUp` / `XF86MonBrightnessDown` | Screen brightness up/down |
| `Shift` + brightness key | Adjust brightness on the current monitor |
| `XF86MonBrightnessCycle` / `Shift+XF86MonBrightnessCycle` | Cycle brightness / cycle brightness on current monitor |
| `XF86KbdBrightnessUp` / `XF86KbdBrightnessDown` / `XF86KbdLightOnOff` | Keyboard backlight up / down / toggle |
| `XF86TouchpadToggle` or `Ctrl+Super+XF86TouchpadToggle` | Toggle the touchpad |
| `XF86Calculator` | Launch the calculator |
| `XF86Search` | Launch search |
| `XF86Battery` | Show battery status |
| `XF86WLAN` / `XF86UWB` / `XF86RFKill` | Toggle airplane mode (RF kill) |
| `XF86Bluetooth` | Toggle Bluetooth airplane mode (Bluetooth RF kill) |
| `XF86PowerOff` | Power button action (interactive dialog on this workstation) |
| `XF86Sleep` | Suspend |

## Dash to Dock (dock)

The `dash-to-dock@micxgx.gmail.com` extension is enabled by the GNOME
appearance stage. On this setup the dock is **bottom**, auto-hiding/intellihiding
(`autohide=true`, `intellihide=true`, `intellihide-mode=ALL_WINDOWS`) with 44 px
icons and 0.8 background opacity, preferring the `HDMI-1` connector when
present.

| Input | Action |
|---|---|
| `Super+Q` | Show dock and slot numbers for 2 seconds (`shortcut = ['<Super>q']`) |
| `Super+1` … `Super+0` | Activate/cycle dock app slot 1–10 (`click-action = cycle-windows`) |
| `Super+Ctrl+1` … `Super+Ctrl+0` | New window for dock app slot 1–10 (Ctrl+click behavior) |
| `Super+Shift+1` … `Super+Shift+0` | Shift+click behavior for dock app slot 1–10 (currently minimize) |
| Left click | Cycle focused app's windows, otherwise activate/launch (`click-action = cycle-windows`) |
| Middle click | Launch a new window (`middle-click-action = launch`) |
| `Shift`+left click | Minimize (`shift-click-action = minimize`) |
| `Shift`+middle click | Launch a new window (`shift-middle-click-action = launch`) |
| `Ctrl`+left click | Launch a new window |
| Scroll over a dock icon | Cycle that running app's windows (`scroll-action = cycle-windows`); ignored for non-running apps |

## GPaste clipboard (`Super+V`)

[`scripts/fedora/11-clipboard.sh`](../scripts/fedora/11-clipboard.sh) installs
GPaste, enables `GPaste@gnome-shell-extensions.gnome.org`, sets
`org.gnome.GPaste show-history` to `Super+V`, and reduces
`org.gnome.shell.keybindings toggle-message-tray` to only `Super+M` (stock
default is `Super+V` and `Super+M`).

Inside the GPaste menu opened by `Super+V`:

| Shortcut / input | Action |
|---|---|
| Type text | Search/filter the history (the search field receives focus on open when history is non-empty) |
| `Up` / `Down` | Move through displayed history entries |
| `Enter` / `Space` | Select/copy the focused entry (the menu closes because `close-on-select=true`) |
| `Ctrl+0` … `Ctrl+9` | Activate displayed row 1–10 directly (holding `Ctrl` shows index labels 0–9) |
| `Delete` / `Backspace` | Delete the focused history entry |
| `Menu` / `Shift+F10` or right-click | Open actions for the focused/clicked text entry |
| `Esc` | Close the menu |

GPaste's global shortcuts are enabled (`keybindings-enabled=true`):

| Shortcut | Action |
|---|---|
| `Super+V` | Show clipboard history menu **(custom; stock GPaste default is `Ctrl+Alt+H`)** |
| `Ctrl+Alt+G` | Launch the GPaste graphical UI |
| `Ctrl+Alt+S` | Mark the active item as a password |
| `Ctrl+Alt+V` | Delete the first history element (`pop`) |
| `Ctrl+Alt+U` | Upload the first history element to the configured pastebin |
| `Ctrl+Alt+O` / `Ctrl+Alt+P` | Sync clipboard to primary selection / primary selection to clipboard |

> `Ctrl+Alt+U` uses GPaste's `upload-command` (default
> `curl -sS --data-binary @- https://paste.c-net.org/`). Do not upload passwords
> or other sensitive clipboard content.

Useful CLI commands (`gpaste-client --help` lists all commands):

```bash
gpaste-client history
gpaste-client search <pattern>
gpaste-client get <uuid>
gpaste-client select <uuid>
gpaste-client favourite <uuid>
gpaste-client delete <uuid>
gpaste-client ui
```

## Customizing and overriding shortcuts

**GUI:** `Settings` → `Keyboard` → `View and Customize Shortcuts`, or search
for **Keyboard Shortcuts** in Settings. Select a category or search for an
action, then set or clear its shortcut.

**CLI (dconf through `gsettings`):** GNOME settings are live in dconf rather
than tracked as dotfiles. The repo scripts set the custom clipboard/notification
bindings with:

```bash
gsettings set org.gnome.GPaste show-history "'<Super>v'"
gsettings set org.gnome.shell.keybindings toggle-message-tray "['<Super>m']"
```

Useful inspection/reset commands:

```bash
# Show current clipboard/notification shortcuts
gsettings get org.gnome.GPaste show-history          # expected: '<Super>v'
gsettings get org.gnome.shell.keybindings toggle-message-tray  # expected: ['<Super>m']

# Reset GPaste to its stock show-history key (<Ctrl><Alt>H)
gsettings reset org.gnome.GPaste show-history

# Reset the notification list to stock (restores <Super>v too; conflicts with GPaste)
gsettings reset org.gnome.shell.keybindings toggle-message-tray

# Inspect or change Dash to Dock hotkeys/overlay
gsettings get org.gnome.shell.extensions.dash-to-dock hot-keys
gsettings get org.gnome.shell.extensions.dash-to-dock shortcut
gsettings get org.gnome.shell.extensions.dash-to-dock shortcut-text
# 'shortcut' is the actual binding; 'shortcut-text' is its display label
gsettings set org.gnome.shell.extensions.dash-to-dock shortcut "['<Super>q']"
gsettings set org.gnome.shell.extensions.dash-to-dock shortcut-text "'<Super>q'"

# List all keys for a schema
gsettings list-recursively org.gnome.GPaste | sort
gsettings list-recursively org.gnome.shell.extensions.dash-to-dock | sort
gsettings list-recursively org.gnome.desktop.wm.keybindings | sort
```

Resetting `toggle-message-tray` restores GNOME's schema default
`['<Super>v', '<Super>m']` and can reintroduce a **`Super+V` conflict** with
GPaste. If you remap shortcuts and want the installer to reproduce them, update
`scripts/fedora/11-clipboard.sh` (and its checks in
`scripts/fedora/99-verify.sh`) for GNOME clipboard/notification bindings, or
`scripts/fedora/09-gnome-appearance.sh` for Dash to Dock/extension settings.

After enabling GPaste or GNOME extensions for the first time, log out and back
in so the shell loads them. The workstation also enables other shell extensions
for UI customization (Just Perfection, Quick Settings Audio Panel, Bluetooth
Quick Connect, Tailscale, Hide Power Mode, etc.); this guide documents the stock
GNOME, Dash to Dock, and GPaste shortcuts.

## Verification

```bash
gsettings get org.gnome.GPaste show-history
gsettings get org.gnome.shell.keybindings toggle-message-tray
gsettings get org.gnome.shell.extensions.dash-to-dock hot-keys
gsettings get org.gnome.shell.extensions.dash-to-dock shortcut
gsettings get org.gnome.shell.extensions.dash-to-dock shortcut-text
gnome-extensions info GPaste@gnome-shell-extensions.gnome.org
gnome-extensions info dash-to-dock@micxgx.gmail.com
gpaste-client history
sudo ./scripts/fedora/99-verify.sh
```

`99-verify.sh` checks that GPaste is installed/enabled, `show-history` is
`'<Super>v'`, and `toggle-message-tray` is `['<Super>m']`. The GPaste daemon
check is marked a soft check with a re-login hint if the extension/daemon has
not started yet.

See also: [Documentation index](README.md) ·
[Repository README](../README.md) ·
[Hyprland + DMS guide](hyprland-dms-guide.md) ·
[Kitty shortcuts](kitty-shortcuts.md).
