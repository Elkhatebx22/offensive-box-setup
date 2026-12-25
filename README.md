# Offensive Box Setup

Idempotent Bash setup for a **Fedora 45 workstation** and a **Debian/Ubuntu VPS security toolkit**, plus a smart GNOME and/or Hyprland/DMS desktop setup, SSH hardening, log retention, and a root-only interactive dashboard.

The project is plain Bash + plain data manifests: no framework and no remote installers. Package lists and pinned tool versions live in [`manifests/`](manifests/) as INI/TSV files so the installers, dashboard, parity check, and upstream version check share one source of truth.

> **Safety:** these scripts install packages, change services, and can harden SSH or firewall rules. Preview with `--dry-run` first, review the manifests, and use the offensive-security tooling only on systems you own or are explicitly authorized to test.

## Quick Start

### Requirements

- **Workstation:** Fedora 45 (GNOME and/or Hyprland/DMS; GNOME is optional for the Hyprland path, SSH hardening).
- **VPS:** Debian 12/13 or Ubuntu 22.04/24.04/26.04 on `amd64` or `arm64`.
- Root/sudo for system-changing actions, plus network access.
- `bash`, `git`, `make`, `shellcheck`, and `python3` for the offline validation suite.
- Router helper: Python 3 standard library only.

### Clone, validate, and open the dashboard

```bash
git clone https://github.com/Elkhatebx22/offensive-box-setup.git
cd offensive-box-setup

# Offline validation: syntax, ShellCheck, all tests, and non-strict parity
make check

# Root-only interactive dashboard: read-only scan + target-specific actions
sudo ./dashboard.sh
```

`dashboard.sh` must run as root because its menu can change system packages and remote servers. Actions leave the full-screen view, run normally in the terminal, then return to the menu. `NO_COLOR=1` disables colors, non-UTF-8 locales use ASCII glyphs, and non-TTY/`TERM=dumb` runs use numbered prompts.

### Direct installers

```bash
# 1. Smart Fedora 45 setup: scans installed desktops/login manager/launchers,
#    asks update/repo-refresh mode, offers a short dynamic menu, previews every
#    stage's description + exact command, and asks before each stage.
sudo ./scripts/install-fedora.sh --dry-run
sudo ./scripts/install-fedora.sh

# Pinned / non-interactive examples:
sudo ./scripts/install-fedora.sh --dry-run --both --update --yes
sudo ./scripts/install-fedora.sh --hyprland --no-update

# 2. Standalone Hyprland/DMS path (GNOME optional; includes shared repos+shell)
sudo ./scripts/install-hyprland.sh --dry-run
sudo ./scripts/install-hyprland.sh
./scripts/fedora/dotfiles.sh          # normal user, no sudo (optional)

# 3. Debian/Ubuntu VPS hunting server
./scripts/install-vps.sh --list
./scripts/install-vps.sh --dry-run --yes
sudo ./scripts/install-vps.sh --yes
./scripts/install-vps.sh --verify
```

The Fedora installers ask before any installation whether to upgrade packages and refresh repos (`dnf -y upgrade --refresh`), refresh repo metadata only (`dnf makecache --refresh`), or skip updates. Pass `--update`, `--refresh-only`, or `--no-update` to pin that choice instead of being asked. On a TTY without `--yes`, every stage is also confirmed individually (Run / Skip / Quit); non-TTY runs require `--yes` or `--dry-run`, and default an unpinned update mode to upgrade.

## Repository Layout

```text
offensive-box-setup/
├── dashboard.sh                    # Root-only interactive dashboard
├── manifests/
│   ├── fedora-user-apps.ini        # Fedora base, optional, Hyprland/NVIDIA packages
│   ├── fedora-pentest.ini          # Workstation pentest packages/pins/external rows
│   ├── fedora-distrobox.ini        # Apt packages for the Distrobox Debian/Ubuntu container
│   ├── fedora-local-apps.ini       # Pinned local/third-party apps + ownership fields
│   └── vps-hunting-server.ini      # VPS apt packages, pins, and 46 tool rows
├── scripts/
│   ├── install-fedora.sh           # Smart Fedora 45 GNOME/Hyprland/DMS orchestrator
│   ├── install-hyprland.sh         # Standalone Hyprland/DMS orchestrator (GNOME optional)
│   ├── install-vps.sh              # VPS hunting-server stage dispatcher
│   ├── harden-ssh.sh               # SSH/Tailscale/firewall/sysctl hardening
│   ├── check-parity.sh             # Shared tool/data pin parity check
│   ├── check-updates.sh            # Read-only upstream version check
│   ├── fedora/                     # Stages 00–14, 99, audit-apps, dotfiles, Hyprland, verification
│   ├── vps/                        # update, bootstrap, recon, http, fuzz,
│   │                               # vuln, python, wordlists, verify
│   └── maintenance/prune-logs.sh   # Dry-run-first 30-day log retention helper
├── lib/
│   ├── fedora/                     # Shared Fedora helpers (detect, orchestrator, common, ...)
│   ├── vps/                        # Shared VPS helpers
│   └── dashboard/                  # Manifest, scan, remote SSH, UI helpers
├── dotfiles/                       # zsh, kitty, Hyprland/DMS (Dux Files default + Thunar fallback), environment.d
├── docs/
│   ├── README.md                   # Documentation index
│   ├── gnome-shortcuts.md          # GNOME shell, dock, and clipboard shortcuts
│   ├── hyprland-dms-guide.md       # Hyprland + DMS controls, settings, and troubleshooting
│   └── kitty-shortcuts.md          # Kitty keybindings cheat sheet
├── locks/                          # Hash-locked Python/Ruby dependencies (VPS)
├── router/
│   ├── WE_HG8145V5.py              # Optional Huawei router IP-rotation helper
│   ├── test_router.py              # Router helper unit tests
│   └── .env.example                # Placeholder credentials template
├── tests/                          # Non-destructive Bash/Python test suites
├── Makefile                        # check, lint, test, parity, prune-logs
├── .shellcheckrc                   # Shared ShellCheck configuration
├── .githooks/pre-commit            # Runs `make check` before commit
├── .github/workflows/ci.yml        # GitHub Actions CI (make check)
└── README.md
```

Runtime `logs/` directories, `.env` files, router state/logs/history/locks, and `__pycache__` are gitignored.

## 1. Fedora 45 Workstation Setup (GNOME and/or Hyprland/DMS)

Targets **Fedora 45** and requires root for RPM/service stages. `--dry-run`, `--help`, and user-local pentest actions work without root. The smart installer:

1. Scans installed desktops (GNOME, Hyprland, DMS), login managers, and known launchers/apps.
2. Asks before installing anything: upgrade packages + refresh repos (`dnf -y upgrade --refresh`), refresh repo metadata only (`dnf makecache --refresh`), or skip.
3. Shows a short dynamic menu based on what is installed: GNOME + apps, Hyprland/DMS (skip GNOME stages), both, Customize stages/extras/login manager/NVIDIA/dotfiles/update mode, or Verify only.
4. Prints a plan preview with each stage’s description and exact command; you can confirm, customize, or quit, and then choose Run / Skip / Quit per stage unless `--yes` or `--dry-run`.
5. Prints a Run summary and next-step tips (including verification and guide references).

```bash
sudo ./scripts/install-fedora.sh              # interactive smart setup
sudo ./scripts/install-fedora.sh --dry-run    # preview, no changes
sudo ./scripts/install-fedora.sh --gnome --update --yes   # non-interactive GNOME path
```

| Flag | Effect |
|---|---|
| `--dry-run` | Preview every stage without changing the system; verification stages are skipped in dry-run |
| `--gnome` / `--hyprland` / `--both` | Pin the desktop path and skip the main menu |
| `--update` / `--refresh-only` / `--no-update` | Pin the preflight update choice; otherwise asked interactively (non-TTY/--yes defaults to upgrade) |
| `--yes`, `-y` | Accept the plan and every stage without prompting; useful for non-interactive runs |
| `--nvidia` | Include the NVIDIA driver (auto branch) in GNOME/Hyprland plans; refused for Kepler/470xx |
| `--greetd` / `--sddm` / `--no-greeter` | Hyprland login manager choice |
| `--dotfiles` / `--no-dotfiles` / `--force-dotfiles` | Include (default), skip, or overwrite modified Hyprland dotfiles |
| `--optional` | Include `[dev-optional]`: Java 25, Maven |
| `--lms` | Include `[dev-lms]`: MariaDB, Valkey, Frappe/LMS build deps |
| `--flatpak` | Include `[flatpak]` apps |
| `--third-party` | Tailscale + VS Code via `06-extra-apps.sh --all` |
| `--spotify` / `--spicetify` | Spotify Flatpak / Spotify + Spicetify CLI + Marketplace |
| `--pentest` | Security/web pentest tooling (`08-pentest.sh --all`) |
| `--appearance` | Apply saved GNOME dock/theme/wallpaper (GNOME/both paths only; rejected for Hyprland-only plans) |
| `--vencord` | Vencord Installer CLI, Discord patch, 40-plugin preset |
| `--local-apps` | Pinned local/third-party apps (`14-local-apps.sh`): Antigravity IDE/App/CLI, GNOME GTK4 Theme Switcher, T3 Code, Codex, Pi |
| `--help` | Show help |

### Fedora stages

| Stage | What it does |
|---|---|
| `00-system-update.sh` | Preflight-update stage: upgrade installed packages + refresh repos (`dnf -y upgrade --refresh`), or `--refresh-only` (`dnf makecache --refresh`), or omit the stage by choosing skip |
| `01-repos-media.sh` | RPM Fusion, OpenH264, media codecs/players; opt-in `--spotify` / `--spicetify` |
| `02-apps-fonts.sh` | Desktop apps and Arabic/UI/coding fonts; opt-in `--flatpak` |
| `03-dev.sh` | Core dev toolchain; opt-in `--optional` (Java/Maven) and `--lms` |
| `04-kvm.sh` | KVM/libvirt/QEMU/virt-manager, libvirt group and service |
| `05-system.sh` | System/network/storage utilities and baseline services |
| `06-extra-apps.sh` | Opt-in third-party apps (`--third-party` -> `--all`): Tailscale, VS Code |
| `07-spicetify.sh` | Opt-in Spotify + Spicetify CLI/Marketplace setup |
| `08-pentest.sh` | Opt-in security/web pentest toolchain (`--pentest`) |
| `09-gnome-appearance.sh` | Opt-in GNOME appearance restore (`--appearance`) |
| `10-zsh.sh` | zsh + autosuggestions + syntax highlighting; kitty nightly with Arabic bidi; dotfiles |
| `11-clipboard.sh` | GPaste clipboard history + GNOME extension |
| `12-memory.sh` | `uresourced` active-session protection + 8 GiB Btrfs swapfile fallback |
| `13-vencord.sh` | Opt-in Vencord Discord client mod (`--vencord`) |
| `14-local-apps.sh` | Opt-in pinned local/third-party apps (`--local-apps`) from `manifests/fedora-local-apps.ini`: Antigravity IDE (`/opt`), Antigravity App + CLI (`agy`), GNOME GTK4 Theme Switcher, T3 Code (AppImage, icons, CLI runtime, wrappers, user service + drop-ins), OpenAI Codex CLI, and Pi coding agent |
| `99-verify.sh` | PASS/FAIL/WARN verification report |

GNOME preset selections select stages 01–05, 10–12, and `99-verify.sh`; extras map to their option flags (`07-spicetify.sh` is called from Stage 01), and Hyprland stages add the shared repos/shell stages plus `hyprland-dms.sh`, optional dotfiles, and `verify-hyprland.sh`. Every preset is fully customizable before execution; ask per stage unless you pass `--yes` or `--dry-run`.

GNOME Shell, repo-managed custom and `run-or-raise` focus shortcuts, Dash to Dock, GPaste, related zsh aliases, system/media keys, and shortcut customization: [`docs/gnome-shortcuts.md`](docs/gnome-shortcuts.md).

## 2. Fedora 45 Hyprland / DMS Desktop (standalone or beside GNOME)

`install-hyprland.sh` is the standalone Hyprland/DMS smart path; `install-fedora.sh --hyprland` reaches the same path without GNOME stages. It includes the shared `repos` (RPM Fusion/media codecs) and `shell` (zsh + kitty nightly) stages, Hyprland + DMS stack, optional NVIDIA, optional dotfiles, and Hyprland verification; GNOME is optional. It uses the same interactive preflight update choice, dynamic menu/customization, plan preview, per-stage Run/Skip/Quit prompts, and final summary.

Controls, keybindings, DMS settings, and troubleshooting: [`docs/hyprland-dms-guide.md`](docs/hyprland-dms-guide.md). Kitty shortcuts: [`docs/kitty-shortcuts.md`](docs/kitty-shortcuts.md). More documentation: [`docs/README.md`](docs/README.md).

```bash
sudo ./scripts/install-hyprland.sh             # interactive smart path
sudo ./scripts/install-hyprland.sh --dry-run   # preview, no changes
sudo ./scripts/install-hyprland.sh --update --yes   # non-interactive example
```

> ⚠️ By default the login manager switches to **greetd + DMS greeter** (or SDDM
> with `--sddm`). GNOME stays selectable; `switch-login.sh gdm` restores GDM.
> `--no-greeter` installs packages without changing the display manager.

| Flag / script | Effect |
|---|---|
| `install-hyprland.sh --dry-run` | Preview without changes |
| `install-hyprland.sh --update` / `--refresh-only` / `--no-update` | Pin preflight update mode (otherwise asked interactively) |
| `install-hyprland.sh --nvidia` | Run `nvidia-driver.sh --branch auto` first (refused for Kepler/470xx) |
| `install-hyprland.sh --greetd` / `--sddm` / `--no-greeter` | Choose greetd + DMS greeter (default), SDDM Wayland, or keep current display manager without login configs |
| `install-hyprland.sh --dotfiles` / `--no-dotfiles` / `--force-dotfiles` | Include dotfiles + clean desktop defaults (default), skip, or overwrite modified dotfiles when a `.orig-f45` backup exists |
| `install-hyprland.sh --yes` | Accept plan and every stage without prompting |
| `scripts/fedora/hyprland-dms.sh` | Enables COPRs `lionheartp/Hyprland`, `duxlabs/dms-git`, `duxlabs/dux-repo`; installs Hyprland/DMS/utilities + greetd/dux-greeter/SDDM (kitty comes from the shared shell stage; DMS owns notifications — `mako` is not installed); writes `/etc/greetd/config.toml` and `/etc/sddm.conf.d/10-wayland.conf`, installs the default `hypridle.conf`, links display-manager; enables `dms.service`, `dfiles.service`, `hypridle.service`, and `xdg-desktop-autostart.target` via `hyprland-session.target`, plus `dsearch.service` and `oo7-daemon.service` (Secret Service) via `default.target`, with user/system memlock drop-ins for oo7 (`MALLOC_ARENA_MAX=1` keeps its address space within the 64M lock limit); adds user to `input`/`greeter` |
| `scripts/fedora/nvidia-driver.sh` | Optional NVIDIA driver: `620` Turing+, `580xx` Maxwell/Pascal/Volta, `470xx` Kepler Xorg-only/refused; stays on nouveau/NVK when refused |
| `scripts/fedora/dotfiles.sh` | Run WITHOUT sudo: copies `hypr/` + `Thunar/` to `~/.config`, sets Dux Files as default directory/trash/sftp/smb handler and Hyprland file-chooser portal (Thunar stays as fallback), sets DMS wallpaper, applies clean desktop defaults (bar/dock/corners hidden; `SUPER+SHIFT+B` toggles overlays), backs up `*.orig-f45`; keeps kitty unchanged |
| `scripts/fedora/distrobox.sh` | Run WITHOUT sudo: creates/maintains a Debian 13 (or Ubuntu 24.04) Distrobox container and installs apt packages from `manifests/fedora-distrobox.ini`; supports `--package`, `--export-app`, `--recreate`, `--dry-run` |
| `scripts/fedora/switch-login.sh` | `sudo ./scripts/fedora/switch-login.sh {greetd|sddm|gdm}` (`--dry-run` supported) |
| `scripts/fedora/verify-hyprland.sh` | PASS/FAIL/WARN report for the Hyprland/DMS setup (GNOME checks are optional) |

### NVIDIA driver

`nvidia-driver.sh [--branch auto|620|580|470xx] [--dry-run]` auto-selects the
branch. Kepler cards such as the **GT 710** must stay on nouveau/NVK and skip
`--nvidia`. Secure Boot MOK enrollment is manual.

```bash
# RTX/Turing+ or Maxwell/Pascal/Volta:
sudo ./scripts/fedora/nvidia-driver.sh --dry-run
sudo ./scripts/fedora/nvidia-driver.sh
sudo ./scripts/install-hyprland.sh
./scripts/fedora/dotfiles.sh   # normal user (optional)
sudo systemctl reboot
```

At the greeter choose **Hyprland (uwsm-managed)**; GNOME remains selectable.

### Distrobox (Debian / Ubuntu apps)

`distrobox` is installed with the base `[dev]` stage beside `podman`. The
user-level helper creates a Distrobox container and installs apt packages
listed in `manifests/fedora-distrobox.ini` (`[debian]` or `[ubuntu]`):

```bash
./scripts/fedora/distrobox.sh                    # Debian 13 container named "debian"
./scripts/fedora/distrobox.sh --distro ubuntu --name ubuntu
./scripts/fedora/distrobox.sh --package firefox-esr --export-app firefox-esr
./scripts/fedora/distrobox.sh --dry-run
distrobox list
distrobox enter debian
```

Run as your normal user (no sudo). Package installs and exported GUI launchers
stay inside the container; export apps with `distrobox-export --app <app>` and
CLI tools with `distrobox-export --bin /usr/bin/<cmd>` from inside it.

## 3. VPS Hunting Server

Pinned installer for Debian 12/13 or Ubuntu 22.04/24.04/26.04 (amd64/arm64).
[`manifests/vps-hunting-server.ini`](manifests/vps-hunting-server.ini) is the source of truth; builds run as unprivileged `hunter`, installs as root.

```bash
./scripts/install-vps.sh --list                  # stages + pinned tools
./scripts/install-vps.sh --dry-run --yes         # preview, no root needed
sudo ./scripts/install-vps.sh --yes              # full install (includes update)
sudo ./scripts/install-vps.sh --yes --only update
sudo ./scripts/install-vps.sh --yes --only recon,http
./scripts/install-vps.sh --verify                # unprivileged verification
sudo -iu hunter /var/lib/vps-hunting/installer/install-vps.sh --verify
sudo ./scripts/install-vps.sh --yes --force --only python
```

`update`/`bootstrap` run first in a full install; tool stages can run in any order after `bootstrap`. Run tools as `hunter` (`sudo -iu hunter`).

### Manifest and stages

Manifest format (`manifests/vps-hunting-server.ini`):

1. **apt packages**: one name per line.
2. **pinned values**: `KEY=value` (Go toolchain, massdns, gf, SecLists, nuclei templates, Assetnote wordlists).
3. **tools**: tab-separated 9 columns:
   `name  type  version  source  entry  deps  stage  workdir  verify`
   - `go`: Go module path + version
   - `pipx`: PyPI package + release, hash-locked in `locks/python/<name>.txt`
   - `gem`: RubyGems package + release, hash-locked in `locks/ruby/<name>.txt`
   - `gitpy`: git repo URL + full commit SHA; dependencies in `locks/python/<name>.txt`

Python deps are locked in `locks/python/` (plus `build.txt`); Ruby gems in `locks/ruby/wpscan.txt`. Tool stamps include lock hashes. After pin/lock changes: preview with `--dry-run --yes`, install with `--yes --force`, then verify as `hunter`.

| Stage | Installs |
|---|---|
| `update` | `apt-get update` + `apt-get -y upgrade` |
| `bootstrap` | apt packages, `hunter` user/group, Go toolchain |
| `recon` | subfinder, amass, assetfinder, asnmap, dnsx, tlsx, shuffledns, mapcidr, naabu, alterx, uncover, massdns |
| `http` | httpx, katana, hakrawler, gau, getJS, jsluice, sourcemapper, csprecon, meg, gf, anew, unfurl, qsreplace, uro, notify |
| `fuzz` | ffuf, gobuster, nomore403, crlfuzz, dalfox, subzy |
| `vuln` | nuclei, gitleaks, wpscan, sqlmap, interactsh-client |
| `python` | arjun, xnLinkFinder, XSStrike, knockpy, ParamSpider, commix, GraphQLmap, jwt_tool, smuggle |
| `wordlists` | SecLists (pinned sparse checkout), Assetnote HTTP Archive subset, gf patterns, resolvers, nuclei templates |
| `verify` | PASS/FAIL/WARN report (unprivileged) |

`./scripts/install-vps.sh --list` shows the current 46 pinned tool rows
(massdns is built from the pinned `MASSDNS_REF` value).

### Paths and runtime

- Binaries/wrappers: `/usr/local/bin`; Go toolchain: `/usr/local/go`
- pipx venvs: `/opt/pipx`; Python git tools: `/opt/vps-hunting/{tools,venvs}`
- Ruby gems: `/opt/vps-hunting/{gems,gem-bin}`
- Config/data under `/opt/vps-hunting/`: `wordlists/SecLists`, `wordlists/Assetnote`, `config/gf` → `~/.gf`, `config/resolvers.txt`, `nuclei-templates` → `~/nuclei-templates`
- Runtime user: `hunter` (`/home/hunter`); builds in `/var/lib/vps-hunting/build`
- Locks: `/var/lib/vps-hunting/locks`; verify snapshot: `/var/lib/vps-hunting/installer`; stamps: `/var/lib/vps-hunting/stamps`
- Logs: `/var/log/vps-hunting/<stage>/YYYYMMDD-HHMMSS.log` (root); `~/.local/state/vps-hunting/logs/<stage>/` (unprivileged)
- Pins are immutable; no `curl | sh` or `@latest`. Root installs snapshot the installer/manifests/locks to the read-only verify directory. `--verify` refuses root; provider configs live under `hunter`'s `~/.config/...` with `chmod 600`.

## 4. Verification, Logs, and SSH Hardening

```bash
sudo ./dashboard.sh          # root-only dashboard: fast scan + action menu
./scripts/check-updates.sh   # read-only upstream comparison; no writes
```

`dashboard.sh` must run as root; its startup scan is read-only and covers host/target OS, parity, manifest inventory, installed desktops/login manager/launchers on Fedora, and latest verification summary. On Fedora it shows a short context-aware **Fedora desktop** menu (guided smart setup/update, GNOME preview/install, Hyprland/DMS verify/preview/install, or verify) and drives pentest tooling, SSH hardening, logs/retention, and remote VPS scan/verify/update over SSH (credentials kept in memory only). Guided desktop actions run the same installers interactively; previews use plain `--dry-run` commands.

`check-updates.sh` reads pinned versions from `manifests/fedora-pentest.ini`, `manifests/fedora-local-apps.ini`, and `manifests/vps-hunting-server.ini` and queries upstream without editing files; `--strict` exits non-zero if any pin is outdated or uncheckable. It needs `curl` and `python3` (optionally `git`); set `GITHUB_TOKEN` if needed.

`scripts/fedora/audit-apps.sh` is a read-only, non-root audit of the current Fedora machine against the setup manifests/scripts. It reports installed desktop RPM apps not declared in manifests (ignoring Fedora Workstation defaults), user-installed RPM packages from dnf5 transaction history not covered by manifests/scripts, undeclared **and missing** Flatpaks compared with `[flatpak]`, unmanaged user-local apps/tools (`~/.local/share/applications`, `~/.local/bin`, `~/.local/opt`, `~/Applications`, `/usr/local/bin`, unowned `/usr/share/applications` and `/opt` entries), declared `[external]` pentest tools missing from `~/.local/bin`, missing core packages, and uninstalled optional/add-on sections. Ownership fields in `manifests/fedora-local-apps.ini` mark the pinned Stage 14 apps (`antigravity-ide`, `antigravity`, `agy`, `gnome-theme-switcher`, `t3`, `t3code-desktop`, Codex, Pi, T3 AppImage, icons/desktops, `/usr/local/bin`, `/usr/share/applications`, `/opt`) as managed; the same fields drive the Stage 14 installers, and ownership-only manifest sections are rejected by validation. `--strict` exits non-zero on drift; `--no-flatpak`, `--no-local`, and `--verbose` narrow or expand the report.

| Area | Verify | Logs |
|---|---|---|
| Fedora GNOME setup | `sudo ./scripts/fedora/99-verify.sh` | `logs/<script-name>/` |
| Hyprland/DMS desktop | `sudo ./scripts/fedora/verify-hyprland.sh` | `logs/<script-name>/` |
| VPS hunting server | `sudo -iu hunter /var/lib/vps-hunting/installer/install-vps.sh --verify` | `/var/log/vps-hunting/<stage>/` or `~/.local/state/vps-hunting/logs/<stage>/` |
| Installed apps audit | `./scripts/fedora/audit-apps.sh` (or `--strict`) | read-only (no logs) |
| Cross-project parity | `./scripts/check-parity.sh` (or `--strict`) | n/a |
| Upstream pin check | `./scripts/check-updates.sh` (or `--strict`) | n/a |
| Shell lint + tests | `make check` / `make lint` / `make test` | n/a |

### Log retention

`scripts/maintenance/prune-logs.sh` enforces a default **30-day** policy, dry-run by default and never automatic. Logs are gitignored; never commit them. The dashboard's **Logs & cleanup** menu applies the same 30-day cleanup to the repository `logs/` directory on Fedora and to `/var/log/vps-hunting` plus `/home/hunter/.local/state/vps-hunting/logs` on Debian/Ubuntu.

```bash
make prune-logs                          # dry-run: files older than 30 days
make prune-logs DAYS=14                  # dry-run with shorter threshold
make prune-logs APPLY=1                  # delete files older than 30 days
make prune-logs APPLY=1 DAYS=14          # delete files older than 14 days
scripts/maintenance/prune-logs.sh --log-dir DIR --days N --apply
```

### SSH hardening (`scripts/harden-ssh.sh`)

Idempotent root-required helper for Tailscale-only SSH, firewall zone cleanup, sysctl hardening (including `rp_filter=2` loose mode for Tailscale), optional LAN high-port tightening, and security-only DNF5 automatic updates.

```bash
./scripts/harden-ssh.sh status
sudo ./scripts/harden-ssh.sh full --mode tailscale-ssh --dry-run
sudo ./scripts/harden-ssh.sh full --mode tailscale-ssh
sudo ./scripts/harden-ssh.sh disable-openssh
sudo ./scripts/harden-ssh.sh --user alice full --mode openssh
```

- `--user NAME` selects the target user (default `SUDO_USER` under `sudo`, else current user; direct root must pass `--user`).
- `--mode tailscale-ssh` enables `tailscale set --ssh`; `--mode openssh` uses key-only auth. `--dry-run` changes nothing; `--skip-patch` skips DNF updates; `--reboot` reboots only for a newer kernel with no errors. Backups go under `/var/backups/system-hardening/<timestamp>/`; log is `/var/log/system-hardening.log`.
- Tailscale SSH also needs a tailnet `ssh` ACL rule. The default policy uses `"action": "check"` (browser re-authentication), so `harden-ssh.sh status` reports the detected policy mode. For passwordless/keyless phone logins, merge an `"action": "accept"` rule for `autogroup:member` → `autogroup:self` and `autogroup:nonroot` in [Access controls](https://console.tailscale.com/admin/acls); a `check` rule takes precedence over `accept`. `full` prints the exact snippet.
- On Fedora with SELinux enforcing, `tailscale status` reports an informational `ssh-unavailable-selinux-enabled` health warning. Tailscale 1.70+ falls back to a direct-exec SSH session, so Tailscale SSH works without setting SELinux permissive; do not disable SELinux to silence it. Because the fallback session runs in tailscaled's `unconfined_service_t` domain, keep the tailnet SSH ACL narrow (avoid granting `root` unless needed).

### Lint and tests

```bash
# Preferred entry points (no root, no network, no system writes)
make check        # bash -n + shellcheck + all tests + non-strict parity
make lint         # bash -n + shellcheck only
make test         # all Bash/Python test suites
```

Individual suites: `bash tests/test-libs.sh`, `tests/test-vps-libs.sh`, `tests/test-dashboard-libs.sh`, `tests/test-prune-logs.sh`, `tests/test-harden-ssh.sh`, `tests/test-audit-apps.sh`, `tests/test-fedora-flow.sh`, and `PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s router -p 'test_*.py'`.

GitHub Actions runs the same `make check` workflow on pushes and pull requests; the tracked `.githooks/pre-commit` hook runs it locally before commits.

## 5. Normal Apps and System Utilities

Exact package lists: plain INI/TSV files under [`manifests/`](manifests/) ([`fedora-user-apps.ini`](manifests/fedora-user-apps.ini), [`vps-hunting-server.ini`](manifests/vps-hunting-server.ini)). Security tooling: Section 6.

- **Fedora base:** GNOME apps and fonts, media codecs/players, dev toolchain (GCC/CMake, Git, Python/uv, Node, Go, Neovim), KVM/libvirt, Podman + Distrobox, network/storage/firmware utilities, zsh + kitty nightly (Arabic bidi), GPaste clipboard, `uresourced` + swap fallback.
- **Optional Fedora:** `--optional` Java 25/Maven; `--lms` MariaDB/Valkey/Frappe deps; `--flatpak` Brave, OBS, Spotify, Obsidian, Notion, TickTick, Xmind, FDM, Termius, Outline, Trayscale; `--third-party` Tailscale/VS Code; `--spicetify` Spotify + Spicetify; `--appearance` GNOME dock/theme/icons/cursor/wallpaper; `--vencord` Discord mod; `--local-apps` pinned Antigravity IDE/App/CLI, GNOME GTK4 Theme Switcher, T3 Code, Codex, and Pi (all sha256-pinned in `manifests/fedora-local-apps.ini`; run standalone with `sudo ./scripts/fedora/14-local-apps.sh`).
- **Hyprland/DMS:** Hyprland/DMS stack, greetd/DMS greeter or SDDM, optional NVIDIA 620/580/470xx branches.
- **VPS baseline:** apt base tools/build deps, Go `1.27.5`, Python/pipx + Ruby gem locks, recon utilities (`nmap`, `whois`, DNS clients).
- **Shared baseline:** `git`, `curl`/`wget`, `jq`, `ripgrep`, `tmux`, `zip`/`unzip`, C/C++ toolchain, Python 3 + pip, Go. Workstation uses `uv`; VPS uses `pipx` + virtualenvs. Cloudflare WARP is excluded (no Fedora 45 repo metadata).

## 6. Security Tools, Wordlists, and Templates

Exact tool rows and pins: [`fedora-pentest.ini`](manifests/fedora-pentest.ini) and [`vps-hunting-server.ini`](manifests/vps-hunting-server.ini). Shared pins must match under `./scripts/check-parity.sh` (`--strict` also fails shared unpinned Fedora RPMs).

- **Shared pinned tools (11):** `arjun` `2.2.7`, `dalfox` `v2.13.1`, `gau` `v2.2.4`, `gf` `dcd4c361f9f5`, `httpx` `v1.13.1`, `interactsh-client` `v1.4.1`, `jwt_tool` `3bc7407c` (v2.3.0), `katana` `v1.9.0`, `naabu` `v2.8.0`, `sqlmap` `1.10.12`, `tlsx` `v1.5.4`.
- **Shared tools unpinned on workstation (9):** `asnmap` `v1.2.0`, `dnsx` `v1.3.1`, `ffuf` `v2.3.0`, `gitleaks` `v8.30.1`, `gobuster` `v3.8.2`, `nuclei` `v3.11.1`, `subfinder` `v2.17.0` (all Fedora RPMs; VPS pins these versions), `whatweb` (Fedora RPM; VPS apt), `massdns` `ca811416` (Fedora RPM; VPS source build).
- **Shared pinned data:** SecLists `2026.2` (`145f1f45…`), Assetnote `2026-02-27`, gf patterns `dcd4c361…`, nuclei templates `v10.5.4`; nuclei wrappers force pinned templates.
- **Workstation (`08-pentest.sh`):** `--web` (dnsenum, dnsmap, sherlock, exiftool, httpie, grpcurl, keepassxc, asciinema, lnav); `--network` (tcpdump, wireshark-cli, ngrep, tcpflow, proxychains-ng, sshuttle, sslscan, testssl, impacket, openldap/samba clients); `--external` (mitmproxy `12.3.2`, feroxbuster `v2.14.0`, trufflehog `v3.100.2`, waybackurls `v0.1.0`, jwt_tool); `--burp` `2026.12.4`; `--caido` `0.60.1`; `--wordlists`.
- **VPS-only stages:** recon (amass `v5.1.3`, assetfinder, shuffledns, mapcidr, alterx, uncover); http (hakrawler, getJS, jsluice, sourcemapper, csprecon, meg, anew, unfurl, qsreplace, uro, notify); fuzz (nomore403, crlfuzz, subzy); vuln (wpscan `3.8.28`); python (xnLinkFinder `8.2`, xsstrike, knockpy, paramspider, commix, graphqlmap, smuggle).
- **Paths:** workstation wordlists `~/tools/wordlists`, tools `~/.local/bin` and `~/.local/share/pentest`; VPS `/opt/vps-hunting`, binaries `/usr/local/bin`; provider configs live under `hunter`'s `~/.config/...` (`chmod 600`).

## 7. Router IP Rotation Helper (optional)

[`router/WE_HG8145V5.py`](router/WE_HG8145V5.py) is an optional Python 3 helper for Huawei HG8145V5 routers: rotate the public IP via WAN reconnect or reboot, inspect router/Wi-Fi/device/MAC-filter status (with `--json`), manage Wi-Fi MAC access, and keep IP history.

```bash
install -d -m 700 ~/.config/rotate-ip
cp router/.env.example ~/.config/rotate-ip/.env
chmod 600 ~/.config/rotate-ip/.env
# edit ~/.config/rotate-ip/.env with ROUTER_USER / ROUTER_PASS

python3 router/WE_HG8145V5.py --help
python3 router/WE_HG8145V5.py --status --json
python3 router/WE_HG8145V5.py --dry-run
python3 router/WE_HG8145V5.py --mode wan
python3 router/WE_HG8145V5.py --history
```

- HTTPS only (plain HTTP is refused); verification uses a CA certificate from `ROUTER_CA_CERT`, `--ca-cert`, or `~/.config/home-router-tls/ca.crt` when present.
- Only `ROUTER_USER`, `ROUTER_PASS`, `ROUTER_LOG_FILE`, and `ROUTER_CA_CERT` are loaded from the private `.env`; values stay in-process and are not exported to child processes.
- State/log/history/lock files default to `~/.local/state/rotate-ip/` and are gitignored.
- Unit tests: `make test` (or `PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s router -p 'test_*.py'`).

## Secrets and Runtime State

- Never commit real credentials, API keys, SSH private keys, or target data.
- `router/.env.example` contains placeholders only; copy it to `~/.config/rotate-ip/.env` with mode `0600`.
- `logs/`, `.env`, `router/*.log`, `router/*.lock`, `router/ip_history.txt`, and `__pycache__/` are ignored by Git.
- Dashboard actions that connect to a VPS keep credentials in memory only and clear them when you disconnect.
