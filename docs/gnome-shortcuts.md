# GNOME Shortcuts Cheat Sheet

Effective shortcuts for the **Fedora 45 GNOME Shell 51.2** workstation setup in
this repo. These are GNOME session shortcuts configured by
[`scripts/fedora/09-gnome-appearance.sh`](../scripts/fedora/09-gnome-appearance.sh)
and [`scripts/fedora/11-clipboard.sh`](../scripts/fedora/11-clipboard.sh), plus
repo-managed custom/run-or-raise shortcuts, search/launcher and media
extensions, stock GNOME/Fedora bindings and installed extensions.

- **(custom)** marks a binding that differs from stock GNOME/Fedora defaults.
- **(Dash to Dock)** and **(GPaste)** mark extension/daemon bindings.
- `Super` is the **Windows/Command** key.
- Hyprland/DMS uses a different shortcut set: see
  [`hyprland-dms-guide.md`](hyprland-dms-guide.md). Terminal-specific shortcuts
  and the kitty opacity caveat are in
  [`kitty-shortcuts.md`](kitty-shortcuts.md).

## Repo-managed custom shortcuts

[`09-gnome-appearance.sh`](../scripts/fedora/09-gnome-appearance.sh) creates
these custom shortcuts through GSettings
(`org.gnome.settings-daemon.plugins.media-keys.custom-keybinding`). Each entry
has a stable path under
`/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/offensive_box_setup_<id>/`
and is merged into `custom-keybindings`; existing user-defined shortcuts are
preserved.

| Shortcut | Action | Command |
|---|---|---|
| `Super+Return` | Open Kitty terminal | `~/.local/kitty.app/bin/kitty` |
| `Super+Alt+T` | Open terminal in the offensive-box-setup repo | `~/.local/kitty.app/bin/kitty --directory ~/Projects/offensive-box-setup` |

Commands use absolute paths on purpose: GNOME custom shortcuts run with the
session `PATH` (`/usr/local/bin:/usr/bin`), so `~/.local/bin/kitty` and
interactive zsh aliases are not available to them. The selected chords are free
of the stock GNOME, Dash to Dock, GPaste, and run-or-raise bindings below; do
not reuse `Super+V`, `Super+M`, `Super+Q`, `Super+1`…`0`, or window/workspace
arrows.

### Focus-or-launch shortcuts (`run-or-raise`)

On Wayland, GNOME custom shortcuts only run a command: launching `firefox`,
`code`, or a Flatpak app opens a new window instead of switching to the
existing one, and `wmctrl`/`xdotool` cannot focus native Wayland windows. Stage
09 therefore installs the pinned
[`run-or-raise`](https://extensions.gnome.org/extension/1336/run-or-raise/) v49
GNOME Shell extension (`run-or-raise@edvard.cz`), enables it, and writes a
managed block to `~/.config/run-or-raise/shortcuts.conf` while preserving other
user entries.

| Shortcut | App | Command | Matched `wm_class` |
|---|---|---|---|
| `Super+B` | Burp Suite | `~/.local/opt/burpsuite/BurpSuite` | `install4j-burp-StartBurp` |
| `Super+Shift+T` | T3 Code | `~/.local/bin/t3code-desktop` | `com.t3tools.T3Code` |
| `Super+Shift+A` | Antigravity App | `~/.local/opt/antigravity/antigravity-app` | `antigravity-app` |
| `Super+Shift+I` | Antigravity IDE | `/opt/antigravity-ide/antigravity-ide` | `Antigravity` |

Each shortcut focuses/cycles an existing matching window or launches the command
if the app is not running. These cover the pinned apps outside the dock's first
ten `Super+1`…`0` slots, independent of dock order. The generated config uses
absolute paths because the extension launches commands without an interactive
shell. These chords avoid the stock GNOME, GPaste, Dash to Dock, and
repo-managed custom-shortcut bindings.

> **First-time install:** after `run-or-raise` is first installed/enabled, log
> out and back in so GNOME Shell loads it. Later edits to `shortcuts.conf` take
> effect after disabling and re-enabling `run-or-raise@edvard.cz` (or logging
> out/in).

## Search, launcher and media extensions

Stage 09 pins three extensions.gnome.org ZIPs by version tag and SHA-256,
verifies each archive's metadata UUID, installs them under
`~/.local/share/gnome-shell/extensions/`, records `.ego-pin` stamps, compiles
bundled GSettings schemas, and merges their UUIDs into
`org.gnome.shell enabled-extensions` without dropping existing user
extensions:

| Extension | UUID | Version | EGO tag |
|---|---|---|---|
| [Fuzzy Application Search](https://extensions.gnome.org/extension/8544/) | `fuzzy-application-search@mkhl.codeberg.page` | v3 | `78247` |
| [Launchpad Search](https://extensions.gnome.org/extension/11646/) | `launchpad-search@mateusseiboth.github.io` | v1.4.1 (EGO v6) | `79632` |
| [Dynamic Music Pill](https://extensions.gnome.org/extension/9334/) | `dynamic-music-pill@andbal` | v71 | `78677` |

### GNOME search providers

Native `Super` overview search uses only the trimmed/ordered GNOME search
providers below; unrelated enabled providers are cleared, while Weather remains
at its default-disabled state:

- **Sort order:** Calculator, Nautilus (Files), Settings, GPaste UI, Contacts.
- **Disabled list:** Boxes, Seahorse, GNOME Software, Calendar, Firefox,
  Clocks, Characters.
- **Enabled overrides:** empty (`[]`), so each provider's own default state
  applies; Weather remains at its default-disabled state.

This removes slow or irrelevant remote/application results from the overview
without replacing GNOME's native `Super` search. Fuzzy Application Search
improves app-name matching within that overview; it has no shortcut of its own.

### Launchpad Search (`Super+S`)

Launchpad Search provides the Spotlight-style launcher (apps, open windows,
files, calculations, unit conversions, commands, system actions, web search and
overview search-provider results). Its `toggle-launcher` key is set to
`['<Super>s']`; the extension's own default is `['<Super><Alt>space']`.

Stock GNOME maps `Super+S` to Quick Settings, so Stage 09 also clears
`org.gnome.shell.keybindings toggle-quick-settings` to `[]`. Use the top-bar
Quick Settings menu instead; `Super+S` now opens Launchpad Search.

### Dynamic Music Pill (calm layout)

Stage 09 enables `dynamic-music-pill@andbal` with a stationary panel layout:

- mounted in the top-panel center box first position (`target-container=2`,
  `position-mode=1`), left of the clock;
- fixed 250 px width in the panel (`panel-pill-width=250`, `pill-width=250`)
  with dynamic width disabled (`pill-dynamic-width=false`);
- lyric display enabled (`enable-lyrics=true`) but word-level karaoke and lyric
  fade disabled (`pill-enable-word-level=false`, `lyric-fade-enable=false`);
- scrolling text disabled (`scroll-text=false`).

### Quick Settings Audio Panel (optional widget order)

When the unrelated user-installed Quick Settings Audio Panel extension
(`quick-settings-audio-panel@rayzeq.github.io`) is already present with compiled
schemas, Stage 09 saves its widget order as:

`profile-switcher`, `output-volume-slider`, `perdevice-volume-sliders`,
`balance-slider`, `input-volume-slider`, `applications-volume-sliders`,
`mpris-controllers`.

If that extension is absent, Stage 09 skips this optional setting and leaves all
other user extensions/settings intact.

## Setup-specific and extension shortcuts

The setup-specific clipboard change is that **GPaste owns `Super+V`**, and the
GNOME notification-list binding is reduced to **`Super+M`**. Stock GNOME/Fedora
maps both `Super+V` and `Super+M` to the notification list.

| Shortcut | Action |
|---|---|
| `Super+V` | Open GPaste clipboard history **(custom; GPaste)** |
| `Super+M` | Toggle the GNOME notification list/message tray **(custom: stock also uses `Super+V`)** |
| `Super+S` | Open Launchpad Search **(custom; stock GNOME Quick Settings binding cleared)** |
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
| `Super+S` | Open Launchpad Search **(custom; stock Quick Settings binding cleared)** |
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

# Inspect repo-managed custom shortcuts
gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings
gsettings get "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/offensive_box_setup_terminal/" name
gsettings get "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/offensive_box_setup_terminal/" binding
gsettings get "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/offensive_box_setup_terminal/" command

# Reset the two repo-managed shortcut definitions (leaves their paths
# listed until the custom-keybindings registration is cleaned below)
for id in terminal project_terminal; do
  schema="org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/offensive_box_setup_${id}/"
  gsettings reset "$schema" name
  gsettings reset "$schema" command
  gsettings reset "$schema" binding
done

# Unregister only the two repo-managed paths; other custom shortcuts are kept
python3 - <<'PY'
import ast, subprocess
schema = "org.gnome.settings-daemon.plugins.media-keys"
raw = subprocess.check_output(["gsettings", "get", schema, "custom-keybindings"], text=True).strip()
if raw.startswith("@") and " " in raw:
    raw = raw.split(None, 1)[1]
paths = ast.literal_eval(raw) if raw else []
prefix = "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/offensive_box_setup_"
kept = [p for p in paths if not p.startswith(prefix)]
value = "[" + ", ".join(repr(p) for p in kept) + "]"
subprocess.check_call(["gsettings", "set", schema, "custom-keybindings", value])
PY

# Inspect run-or-raise extension and managed focus shortcuts
gnome-extensions info run-or-raise@edvard.cz
gsettings get org.gnome.shell enabled-extensions
cat ~/.config/run-or-raise/shortcuts.conf

# Inspect or reset GNOME search providers, Launchpad, Dynamic Music Pill and
# Quick Settings Audio Panel settings
gsettings get org.gnome.desktop.search-providers disabled
gsettings get org.gnome.desktop.search-providers enabled
gsettings get org.gnome.desktop.search-providers sort-order
gsettings get org.gnome.shell.keybindings toggle-quick-settings
launchpad_schemas="$HOME/.local/share/gnome-shell/extensions/launchpad-search@mateusseiboth.github.io/schemas"
dmp_schemas="$HOME/.local/share/gnome-shell/extensions/dynamic-music-pill@andbal/schemas"
audio_schemas="$HOME/.local/share/gnome-shell/extensions/quick-settings-audio-panel@rayzeq.github.io/schemas"
gsettings --schemadir "$launchpad_schemas" get org.gnome.shell.extensions.launchpad-search toggle-launcher
gsettings --schemadir "$dmp_schemas" list-recursively org.gnome.shell.extensions.dynamic-music-pill | sort
gsettings --schemadir "$audio_schemas" get org.gnome.shell.extensions.quick-settings-audio-panel widgets-order

# Restore stock Quick Settings Super+S (change Launchpad away first to avoid a conflict)
gsettings --schemadir "$launchpad_schemas" reset org.gnome.shell.extensions.launchpad-search toggle-launcher
gsettings reset org.gnome.shell.keybindings toggle-quick-settings

# Remove only the repo-managed run-or-raise block (keeps user lines)
python3 - <<'PY'
from pathlib import Path
path = Path.home() / ".config/run-or-raise/shortcuts.conf"
if path.exists():
    begin = "# >>> offensive-box-setup run-or-raise >>>"
    end = "# <<< offensive-box-setup run-or-raise <<<"
    kept, in_block = [], False
    for line in path.read_text().splitlines():
        if line == begin:
            in_block = True
        elif line == end:
            in_block = False
        elif not in_block:
            kept.append(line)
    path.write_text("\n".join(kept) + ("\n" if kept else ""))
PY

# Disable or uninstall run-or-raise entirely (removes its focus shortcuts)
gnome-extensions disable run-or-raise@edvard.cz
# rm -rf ~/.local/share/gnome-shell/extensions/run-or-raise@edvard.cz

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
`scripts/fedora/09-gnome-appearance.sh` for Dash to Dock/extension settings,
the repo-managed custom shortcuts, and the `run-or-raise` managed block. Edit or
remove individual profile shortcuts in **Settings → Keyboard → Custom
Shortcuts** or edit non-managed lines in `shortcuts.conf`; re-running Stage 09
restores the two repo-managed custom entries and refreshes the `run-or-raise`
block while leaving unrelated custom entries and user `shortcuts.conf` lines
intact.

After enabling GPaste or GNOME extensions for the first time (including
`run-or-raise`, Fuzzy Application Search, Launchpad Search and Dynamic Music
Pill), log out and back in so the shell loads them. The workstation also
preserves unrelated user extensions for UI customization (Just Perfection,
Quick Settings Audio Panel, Bluetooth Quick Connect, Tailscale, Hide Power Mode,
etc.); this guide documents stock GNOME, Dash to Dock, GPaste, the repo-managed
custom shortcuts, the trimmed search providers, pinned search/media extensions
and the `run-or-raise` focus shortcuts.

## Verification

```bash
gsettings get org.gnome.GPaste show-history
gsettings get org.gnome.shell.keybindings toggle-message-tray
gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings
gsettings get "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/offensive_box_setup_terminal/" binding
gsettings get org.gnome.shell.extensions.dash-to-dock hot-keys
gsettings get org.gnome.shell.extensions.dash-to-dock shortcut
gsettings get org.gnome.shell.extensions.dash-to-dock shortcut-text
gnome-extensions info GPaste@gnome-shell-extensions.gnome.org
gnome-extensions info dash-to-dock@micxgx.gmail.com
gnome-extensions info run-or-raise@edvard.cz
gnome-extensions info fuzzy-application-search@mkhl.codeberg.page
gnome-extensions info launchpad-search@mateusseiboth.github.io
gnome-extensions info dynamic-music-pill@andbal
gsettings get org.gnome.desktop.search-providers disabled
gsettings get org.gnome.desktop.search-providers enabled
gsettings get org.gnome.desktop.search-providers sort-order
gsettings get org.gnome.shell.keybindings toggle-quick-settings
launchpad_schemas="$HOME/.local/share/gnome-shell/extensions/launchpad-search@mateusseiboth.github.io/schemas"
dmp_schemas="$HOME/.local/share/gnome-shell/extensions/dynamic-music-pill@andbal/schemas"
audio_schemas="$HOME/.local/share/gnome-shell/extensions/quick-settings-audio-panel@rayzeq.github.io/schemas"
gsettings --schemadir "$launchpad_schemas" get org.gnome.shell.extensions.launchpad-search toggle-launcher
gsettings --schemadir "$dmp_schemas" get org.gnome.shell.extensions.dynamic-music-pill pill-width
gsettings --schemadir "$dmp_schemas" get org.gnome.shell.extensions.dynamic-music-pill panel-pill-width
gsettings --schemadir "$dmp_schemas" get org.gnome.shell.extensions.dynamic-music-pill target-container
gsettings --schemadir "$dmp_schemas" get org.gnome.shell.extensions.dynamic-music-pill position-mode
gsettings --schemadir "$audio_schemas" get org.gnome.shell.extensions.quick-settings-audio-panel widgets-order
cat ~/.config/run-or-raise/shortcuts.conf
gpaste-client history
sudo ./scripts/fedora/99-verify.sh
```

`99-verify.sh` checks that GPaste is installed/enabled, `show-history` is
`'<Super>v'`, and `toggle-message-tray` is `['<Super>m']`. It also soft-checks
the two repo-managed custom shortcuts, their registration, and that their
chords do not conflict with reserved GNOME/GPaste/Dash-to-Dock keys or other
custom shortcuts. For focus-or-launch behavior it soft-checks that
`run-or-raise` is installed and enabled, that its expected shortcut entries are
configured, and that its chords avoid reserved keys and other custom
shortcuts. Search checks soft-verify the trimmed/ordered providers, cleared
Quick Settings `Super+S`, installed/enabled Fuzzy Application Search, Launchpad
Search and Dynamic Music Pill extensions (including required files and compiled
schemas), Launchpad's `Super+S` binding, Dynamic Music Pill's calm settings,
and the optional Quick Settings Audio Panel widget order. The GPaste daemon
check is marked a soft check with a re-login hint if the extension/daemon has
not started yet.

## Related shell aliases (zsh)

Interactive zsh aliases live in [`dotfiles/zshrc`](../dotfiles/zshrc) and are
installed to `~/.zshrc` by [`10-zsh.sh`](../scripts/fedora/10-zsh.sh). They are
terminal-only and are **not** usable in GNOME custom shortcuts.

- General: `vim` → `nvim` (when installed), `c` (clear), `r` (reset), `..`, `cls`, `genpass`
  (openssl random password; intentionally not named `pass` to avoid shadowing password-store), `prime` (NVIDIA PRIME offload function)
- `eza`: `l`, `ls`, `ll`, `la`, `ld`, `lt` (only when `eza` is installed)
- `bat`: `cat` (when `bat` is installed)
- `dnf`: `i` (install), `un` (remove), `u` (upgrade), `pl` (list installed), `s` (search), `si` (info), `cl` (autoremove + clean)
- Repo: `router` / `rotate-ip` run the `WE_HG8145V5.py` helper (override with `ROUTER_HELPER`)

Never bind `un`, `u`, or `cl` to global GNOME shortcuts: they are interactive
package-management aliases and GNOME executes shortcut commands directly.

See also: [Documentation index](README.md) ·
[Repository README](../README.md) ·
[Hyprland + DMS guide](hyprland-dms-guide.md) ·
[Kitty shortcuts](kitty-shortcuts.md).
