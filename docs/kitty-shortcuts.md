# Kitty Shortcuts Cheat Sheet

Effective shortcuts for the kitty setup in this repo (`dotfiles/kitty/kitty.conf`,
mirrored to `~/.config/kitty/kitty.conf`), verified on **kitty 0.51.1+nightly**
(`0.51.1+nightly.2026-12-21.9775db3406` on Fedora 45).

- `kitty_mod` is **Ctrl+Shift** on Linux.
- **“then”** means: press the first combination, release it, then press the next key.
- **(custom)** marks bindings that differ from stock kitty.
- Letter shortcuts use `--allow-fallback=shifted,ascii` so they keep working on
  the Arabic keyboard layout.
- Shell-integration features work because `shell_integration enabled` is set in
  `kitty.conf`.
- GNOME desktop shortcuts (including the `F11` fullscreen note) are in
  [`gnome-shortcuts.md`](gnome-shortcuts.md); Hyprland/DMS controls are in
  [`hyprland-dms-guide.md`](hyprland-dms-guide.md).

## Clipboard & selection

| Shortcut | Action |
|---|---|
| `Ctrl+Shift+C` | Copy selection; if nothing is selected, copy the last command’s output **(custom)** |
| `Ctrl+Shift+V` | Paste system clipboard |
| `Ctrl+Shift+S` or `Shift+Insert` | Paste primary selection (last mouse selection) |
| `Ctrl+Shift+O` | Pass selection to the default open program |
| Mouse selection | Automatically copied to the clipboard because `copy_on_select yes` is set |

## Scrolling & scrollback

| Shortcut | Action |
|---|---|
| `Ctrl+Shift+Up` / `Ctrl+Shift+Down` | Scroll up/down one line, without animation **(custom; overrides stock smooth scrolling)** |
| `Ctrl+Shift+K` / `Ctrl+Shift+J` | Scroll up/down one line, smooth animation |
| `Shift+PageUp` / `Shift+PageDown` | Scroll one page **(custom)** |
| `Ctrl+Shift+PageUp` / `Ctrl+Shift+PageDown` | Scroll one page |
| `Ctrl+Shift+Home` / `Ctrl+Shift+End` | Jump to top / bottom of scrollback |
| `Ctrl+Shift+Z` / `Ctrl+Shift+X` | Jump to previous / next shell prompt |
| `Ctrl+Shift+H` | Open scrollback in a pager |
| `Ctrl+Shift+G` | Show last command’s output in a pager |
| `Ctrl+Shift+/` or `Ctrl+Shift+F` | Search scrollback (`Ctrl+Shift+F` is custom) |

Prompt jumping, search, and last-command-output require shell integration.

## Windows / splits

| Shortcut | Action |
|---|---|
| `Ctrl+Shift+Enter` | New window (split) in current tab |
| `Ctrl+Shift+N` | New OS window |
| `Ctrl+Shift+W` | Close current window/pane |
| `Ctrl+Shift+]` / `Ctrl+Shift+[` | Next / previous window |
| `Ctrl+Shift+1` … `Ctrl+Shift+9`, `0` | Jump to 1st … 10th window |
| `Ctrl+Shift+F7` | Focus a window by overlay label |
| `Ctrl+Shift+F8` | Swap current window with another |
| `Ctrl+Shift+R` | Enter interactive resize mode; follow on-screen keys, `Enter`/`q` exits |
| `Ctrl+Shift+B` | Move window backward in layout |
| Ctrl+Shift+\` (backtick) | Move window to top |
| `Ctrl+Shift+F` | Stock kitty = move window forward; in this config it is now search scrollback, so `move_window_forward` is effectively unbound |

## Tabs

| Shortcut | Action |
|---|---|
| `Ctrl+Shift+T` | New tab |
| `Ctrl+Shift+Q` | Close tab |
| `Alt+1` … `Alt+9` | Go to tab 1–9 **(custom)** |
| `Ctrl+Tab` / `Ctrl+Shift+Tab` | Next / previous tab |
| `Ctrl+Shift+Right` / `Ctrl+Shift+Left` | Next / previous tab |
| `Ctrl+Shift+.` / `Ctrl+Shift+,` | Move tab forward / backward |
| `Ctrl+Shift+Alt+T` | Set tab title |

## Layouts

| Shortcut | Action |
|---|---|
| `Ctrl+Shift+L` | Stock kitty = next layout. **In this config it clears the terminal up to the cursor/prompt and moves the cleared lines into scrollback**, so `next_layout` is effectively unbound |

You can still run **Next layout** from the command palette (`Ctrl+Shift+F3`), or remap it.

## Font size

| Shortcut | Action |
|---|---|
| `Ctrl+=`, `Ctrl++`, `Ctrl+Shift+=`, `Ctrl+Shift++`, `Ctrl+Keypad+` | Increase font size by 1 pt **(custom; stock uses 2 pt)** |
| `Ctrl+-`, `Ctrl+Shift+-`, `Ctrl+Keypad-` | Decrease font size by 1 pt **(custom; stock uses 2 pt)** |
| `Ctrl+Shift+Keypad+` / `Ctrl+Shift+Keypad-` | Increase / decrease by 2 pt — **stock shifted-keypad bindings remain** |
| `Ctrl+0` or `Ctrl+Shift+Backspace` | Reset to configured font size |

**Keypad nuance:** the custom maps cover `Ctrl+Keypad+` / `Ctrl+Keypad-`
without Shift (`CTRL+0xe045` / `CTRL+0xe044`). Holding Shift while pressing
keypad `+`/`-` produces the shifted-keypad events (`SHIFT+CTRL+0xe045` /
`SHIFT+CTRL+0xe044`) and still uses kitty’s stock **±2 pt** bindings. On the
main keyboard, `Ctrl+Shift+=`, `Ctrl+Shift++`, and `Ctrl+Shift+-` list
both stock ±2 and custom ±1; kitty’s `matching_key_actions` prefers the last
simple mapping, so the custom **±1 pt** mapping wins.

## Kitty UI & tools

| Shortcut | Action |
|---|---|
| `F11` or `Ctrl+Shift+F11` | Toggle fullscreen (`F11` is custom) |
| `Ctrl+Shift+F10` | Toggle maximize |
| `Ctrl+Shift+F5` | Reload `kitty.conf` |
| `Ctrl+Shift+F2` | Edit `kitty.conf` |
| `Ctrl+Shift+F1` | Open kitty documentation |
| `Ctrl+Shift+F3` | Open command palette |
| `Ctrl+Shift+F6` | Show debug/config information |
| `Ctrl+Shift+Esc` | Open kitty shell (remote-control console) |
| `Ctrl+Shift+Delete` | Reset terminal state |
| `Ctrl+Shift+U` | Unicode input |
| `Ctrl+Shift+E` | Open a URL using keyboard hints |
| `Ctrl+Shift+A` **then** `M` / `L` / `1` / `D` | Background opacity: +0.1 / −0.1 / 100% / default. **Stock chord; no visible effect in this setup — see below** |

### Background opacity shortcut caveat

The `Ctrl+Shift+A` chord is built into kitty and still appears in its keymap,
but it does **not** visibly change kitty here because three layers force full
opacity:

1. `dotfiles/kitty/kitty.conf` sets `background_opacity 1.0` and leaves
   `dynamic_background_opacity` disabled (kitty’s default). Kitty’s
   `background_opacity` also does not apply to `background_image`; the
   configured `itachi.jpg` is opaque.
2. Hyprland `look.lua` forces an opaque window rule for kitty:
   `hl.window_rule({ match = { class = "^(kitty)$" }, opacity = "1.0 1.0" })`.
   (The same file also pins `thunar` and `dev.duxlabs.files` opaque.)
3. Kitty only allows runtime opacity changes when `dynamic_background_opacity yes`
   was enabled in the config used at startup; enabling it during a reload is not
   enough.

To make the shortcuts visibly work, relax all three:

- In `kitty.conf`, set `background_opacity` below 1 (for example `0.9`) and add
  `dynamic_background_opacity yes`; remove/change the opaque `background_image`
  (or use an image with alpha) if you want the desktop to show through
  kitty’s own background.
- In `~/.config/hypr/look.lua`, remove or relax the `opacity = "1.0 1.0"`
  rule for `class = "^(kitty)$"`.
- Restart kitty completely, reload Hyprland (`SUPER+SHIFT+R` or
  `hyprctl reload`), then use `Ctrl+Shift+A` **then** `M`/`L`/`1`/`D`.

## Path/URL hint chords

Press `Ctrl+Shift+P`, release, then press the second key:

| Then press | Action |
|---|---|
| `F` | Select a path/filename and insert it into the terminal |
| `Shift+F` | Select a path/filename and open it |
| `C` | Choose a file and insert it |
| `D` | Choose a directory and insert it |
| `L` | Select a line and insert it |
| `W` | Select a word and insert it |
| `H` | Select a hash and insert it |
| `N` | Select `filename:linenum` and open it in your editor |
| `Y` | Select a hyperlink |

## Mouse shortcuts

- **Left drag** — select text
- **Double-click** — select word
- **Triple-click** — select line
- **Alt+triple-click** — select from start of line
- **Ctrl+Alt+drag** — rectangular selection
- **Shift+Left click** — extend selection
- **Shift+Right click** — extend selection
- **Right click** — paste clipboard when ungrabbed **(custom; stock kitty extends selection)**
- **Middle click** — paste primary selection
- **Shift+Middle click** — paste primary selection even when the app grabs the mouse
- **Ctrl+Shift+Left click** — open link under cursor
- **Ctrl+Shift+Right click** — show command output under cursor
- **Left click at shell prompt** — move cursor there (shell integration)
- **Drag window borders** — resize layout
- **Tab bar:** click to switch, middle-click to close, double-click empty area for a new tab, double-click a tab to rename, drag tabs to reorder/move/pop out
- If a full-screen app grabs the mouse (`vim`, `htop`, etc.), hold **Shift** while selecting to use kitty’s selection normally

## Overrides and reloading

- The repo copy `dotfiles/kitty/kitty.conf` is the source of truth; keep
  `~/.config/kitty/kitty.conf` identical. `scripts/fedora/10-zsh.sh` installs
  the repo copy (backups as `*.orig-f45`).
- Add custom `map` / `mouse_map` lines **after** the existing ones; the last
  matching binding wins. `map <key>` with no action removes a binding.
- Use `--allow-fallback=shifted,ascii` on letter shortcuts for the Arabic
  keyboard layout, and keep `shell_integration enabled` for prompt jumping,
  last-command-output copy, and related hints.
- Apply edits with `Ctrl+Shift+F5`. Startup-only options such as enabling
  `dynamic_background_opacity` require a full kitty restart.
- `kitty +kitten show_key` shows the key events kitty receives (useful for
  checking shifted/keypad chords).

## Summary of non-stock changes

1. `Ctrl+Shift+C` copies last command output when nothing is selected.
2. `Ctrl+Shift+F` is **search scrollback**, no longer move-window-forward.
3. `Ctrl+Shift+L` is **clear to cursor**, no longer next-layout.
4. Right-click **pastes** instead of extending selection.
5. `Ctrl+Shift+Up/Down` are instant; `J/K` remain smooth.
6. Font changes are 1 pt steps on the main keyboard; shifted keypad remains ±2.
7. `Alt+1…9` switch tabs; `Ctrl+Shift+1…0` still switch windows.

After editing `kitty.conf`, reload it with `Ctrl+Shift+F5`.
The full local config reference is at `~/.local/kitty.app/share/doc/kitty/html/conf.html`.
