# Offensive Box Setup

Idempotent Bash setup for Fedora 45 and Debian/Ubuntu VPS security toolkit.

## Quick Starts

```bash
git clone https://github.com/Elkhatebx22/offensive-box-setup.git
cd offensive-box-setup
make check
sudo ./dashboard.sh
```

## 1. Fedora 45 Workstation Setup (GNOME and/or Hyprland/DMS)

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
| `--appearance` | Apply saved GNOME dock/theme/wallpaper plus pinned search/media extensions (GNOME/both paths only; rejected for Hyprland-only plans) |
| `--vencord` | Vencord Installer CLI, Discord patch, 40-plugin preset |
| `--local-apps` | Pinned local/third-party apps (`14-local-apps.sh`): Antigravity IDE/App/CLI, GNOME GTK4 Theme Switcher, T3 Code, Codex, Pi |
| `--help` | Show help |

## VPS Hunting Server

Pinned installer for Debian 12/13 or Ubuntu 22.04/24.04/26.04 (amd64/arm64).
[`manifests/vps-hunting-server.ini`](manifests/vps-hunting-server.ini) is the source of truth; builds run as unprivileged `hunter`, installs as root.

```bash
./scripts/install-vps.sh --list                  # stages + pinned tools
./scripts/install-vps.sh --dry-run --yes         # preview, no root needed
sudo ./scripts/install-vps.sh --yes              # full install (includes update)
```

## Normal Apps

Exact package lists: plain INI/TSV files under [`manifests/`](manifests/) ([`fedora-user-apps.ini`](manifests/fedora-user-apps.ini), [`vps-hunting-server.ini`](manifests/vps-hunting-server.ini)). Security tooling: Section 6.

- **Fedora base:** GNOME apps and fonts, media codecs/players, dev toolchain (GCC/CMake, Git, Python/uv, Node, Go, Neovim), KVM/libvirt, Podman + Distrobox, network/storage/firmware utilities, zsh + kitty nightly (Arabic bidi), GPaste clipboard, `uresourced` + swap fallback.
- **Optional Fedora:** `--optional` Java 25/Maven; `--lms` MariaDB/Valkey/Frappe deps; `--flatpak` Brave, OBS, Spotify, Obsidian, Notion, TickTick, Xmind, FDM, Termius, Outline, Trayscale; `--third-party` Tailscale/VS Code; `--spicetify` Spotify + Spicetify; `--appearance` GNOME dock/theme/icons/cursor/wallpaper + pinned search/media extensions; `--vencord` Discord mod; `--local-apps` pinned Antigravity IDE/App/CLI, GNOME GTK4 Theme Switcher, T3 Code, Codex, and Pi (all sha256-pinned in `manifests/fedora-local-apps.ini`; run standalone with `sudo ./scripts/fedora/14-local-apps.sh`).
- **Hyprland/DMS:** Hyprland/DMS stack, greetd/DMS greeter or SDDM, optional NVIDIA 620/580/470xx branches.
- **VPS baseline:** apt base tools/build deps, Go `1.27.5`, Python/pipx + Ruby gem locks, recon utilities (`nmap`, `whois`, DNS clients).
- **Shared baseline:** `git`, `curl`/`wget`, `jq`, `ripgrep`, `tmux`, `zip`/`unzip`, C/C++ toolchain, Python 3 + pip, Go. Workstation uses `uv`; VPS uses `pipx` + virtualenvs. Cloudflare WARP is excluded (no Fedora 45 repo metadata).

## Security Tools

Exact tool rows and pins: [`fedora-pentest.ini`](manifests/fedora-pentest.ini) and [`vps-hunting-server.ini`](manifests/vps-hunting-server.ini). Shared pins must match under `./scripts/check-parity.sh` (`--strict` also fails shared unpinned Fedora RPMs).

- **Shared pinned tools (11):** `arjun` `2.2.7`, `dalfox` `v2.13.1`, `gau` `v2.2.4`, `gf` `dcd4c361f9f5`, `httpx` `v1.13.1`, `interactsh-client` `v1.4.1`, `jwt_tool` `3bc7407c` (v2.3.0), `katana` `v1.9.0`, `naabu` `v2.8.0`, `sqlmap` `1.10.12`, `tlsx` `v1.5.4`.
- **Shared tools unpinned on workstation (9):** `asnmap` `v1.2.0`, `dnsx` `v1.3.1`, `ffuf` `v2.3.0`, `gitleaks` `v8.30.1`, `gobuster` `v3.8.2`, `nuclei` `v3.11.1`, `subfinder` `v2.17.0` (all Fedora RPMs; VPS pins these versions), `whatweb` (Fedora RPM; VPS apt), `massdns` `ca811416` (Fedora RPM; VPS source build).
- **Shared pinned data:** SecLists `2026.2` (`145f1f45…`), Assetnote `2026-02-27`, gf patterns `dcd4c361…`, nuclei templates `v10.5.4`; nuclei wrappers force pinned templates.
- **Workstation (`08-pentest.sh`):** `--web` (dnsenum, dnsmap, sherlock, exiftool, httpie, grpcurl, keepassxc, asciinema, lnav); `--network` (tcpdump, wireshark-cli, ngrep, tcpflow, proxychains-ng, sshuttle, sslscan, testssl, impacket, openldap/samba clients); `--external` (mitmproxy `12.3.2`, feroxbuster `v2.14.0`, trufflehog `v3.100.2`, waybackurls `v0.1.0`, jwt_tool); `--burp` `2026.12.4`; `--caido` `0.60.1`; `--wordlists`.
- **VPS-only stages:** recon (amass `v5.1.3`, assetfinder, shuffledns, mapcidr, alterx, uncover); http (hakrawler, getJS, jsluice, sourcemapper, csprecon, meg, anew, unfurl, qsreplace, uro, notify); fuzz (nomore403, crlfuzz, subzy); vuln (wpscan `3.8.28`); python (xnLinkFinder `8.2`, xsstrike, knockpy, paramspider, commix, graphqlmap, smuggle).
- **Paths:** workstation wordlists `~/tools/wordlists`, tools `~/.local/bin` and `~/.local/share/pentest`; VPS `/opt/vps-hunting`, binaries `/usr/local/bin`; provider configs live under `hunter`'s `~/.config/...` (`chmod 600`).