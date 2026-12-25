#!/usr/bin/env bash
# Remove Hyprland/DMS/login stack and its system leftovers, preserving GDM/GNOME.
set -euo pipefail

if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
  printf 'error: run this script with sudo: sudo bash %s\n' "$0" >&2
  exit 1
fi

TARGET_USER=${SUDO_USER:-elkhateb}
if ! getent passwd "$TARGET_USER" >/dev/null 2>&1; then
  printf 'error: target user %s not found\n' "$TARGET_USER" >&2
  exit 1
fi
TARGET_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
if [[ -z $TARGET_HOME || ! -d $TARGET_HOME ]]; then
  printf 'error: target home %s is not a directory\n' "${TARGET_HOME:-<empty>}" >&2
  exit 1
fi

say() { printf '\n==> %s\n' "$*"; }
warn() { printf 'WARN: %s\n' "$*" >&2; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

say "Preflight checks"
systemctl is-active --quiet gdm.service \
  || die "gdm.service is not active; refusing to change login packages"
systemctl is-enabled --quiet gdm.service \
  || die "gdm.service is not enabled; refusing to change login packages"
dm_target=$(readlink -f /etc/systemd/system/display-manager.service || true)
[[ $dm_target == /usr/lib/systemd/system/gdm.service ]] \
  || die "display-manager.service points to '${dm_target}', expected gdm.service"
for pkg in gdm oo7-daemon oo7-portal pam_oo7 xdg-desktop-portal-gtk kitty grim; do
  rpm -q "$pkg" >/dev/null 2>&1 \
    || die "critical package ${pkg} is not installed; aborting"
done
printf 'GDM active/enabled; display-manager -> %s; critical packages present.\n' "$dm_target"

say "Backing up system files"
backup_dir="/root/hyprland-remove-system-backup-$(date +%Y%m%d-%H%M%S)"
install -d -m 700 "$backup_dir"
for path in \
  /etc/greetd \
  /etc/selinux/targeted/contexts/files/file_contexts.local \
  /etc/sddm.conf; do
  if [[ -e $path ]]; then
    cp -a --parents "$path" "$backup_dir"
  fi
done
printf 'System backup: %s\n' "$backup_dir"

# Hyprland/DMS/login packages plus unused Hyprland-oriented extras.
all_packages=(
  hyprland hyprland-uwsm uwsm hyprland-guiutils hyprcursor
  hypridle hyprlock hyprpaper hyprpicker hyprpolkitagent hyprsunset
  quickshell-git dms dms-cli dux-calendar dux-files dux-search
  xdg-desktop-portal-hyprland matugen
  greetd dux-greeter sddm sddm-wayland-generic nwg-look
  Thunar fuzzel wofi wlogout swappy wf-recorder xsel slurp qt5ct qt6ct
)
remove_packages=()
for pkg in "${all_packages[@]}"; do
  if rpm -q "$pkg" >/dev/null 2>&1; then
    remove_packages+=("$pkg")
  fi
done

if (( ${#remove_packages[@]} > 0 )); then
  say "Reviewing DNF removal transaction"
  dry_output=$(dnf remove --assumeno "${remove_packages[@]}" 2>&1 || true)
  if printf '%s\n' "$dry_output" \
    | grep -Eq '^[[:space:]]+(gdm|oo7-daemon|oo7-portal|pam_oo7|kitty|xdg-desktop-portal-gtk|gnome-shell|nautilus|grim|flameshot)[[:space:]]'; then
    printf '%s\n' "$dry_output" >&2
    die "critical package appears in the planned removal transaction"
  fi
  printf '%s\n' "$dry_output" \
    | grep -E '^(Removing:|Removing unused dependencies:|Transaction Summary:|[[:space:]]+Removing:|After this operation)' || true

  say "Removing Hyprland/DMS/login packages"
  dnf remove -y "${remove_packages[@]}"
else
  say "No listed Hyprland/DMS/login packages are installed; skipping DNF remove"
fi

say "Removing Hyprland/DMS COPR repositories and caches"
for spec in lionheartp/Hyprland duxlabs/dms-git duxlabs/dux-repo; do
  if ! dnf copr remove "$spec"; then
    warn "dnf copr remove ${spec} failed; cleaning repo files explicitly"
  fi
done
rm -f -- \
  /etc/yum.repos.d/_copr:copr.fedorainfracloud.org:lionheartp:Hyprland.repo \
  /etc/yum.repos.d/_copr:copr.fedorainfracloud.org:duxlabs:dms-git.repo \
  /etc/yum.repos.d/_copr:copr.fedorainfracloud.org:duxlabs:dux-repo.repo
rm -f -- \
  /etc/dnf/vendors.d/i_copr:copr.fedorainfracloud.org:lionheartp:Hyprland.conf \
  /etc/dnf/vendors.d/o_copr:copr.fedorainfracloud.org:lionheartp:Hyprland.conf \
  /etc/dnf/vendors.d/i_copr:copr.fedorainfracloud.org:duxlabs:dms-git.conf \
  /etc/dnf/vendors.d/o_copr:copr.fedorainfracloud.org:duxlabs:dms-git.conf \
  /etc/dnf/vendors.d/i_copr:copr.fedorainfracloud.org:duxlabs:dux-repo.conf \
  /etc/dnf/vendors.d/o_copr:copr.fedorainfracloud.org:duxlabs:dux-repo.conf
find /var/cache/libdnf5 /var/cache/dnf5daemon-server \
  -maxdepth 1 -type d \
  \( \
    -name 'copr:copr.fedorainfracloud.org:lionheartp:Hyprland-*' -o \
    -name 'copr:copr.fedorainfracloud.org:duxlabs:dms-git-*' -o \
    -name 'copr:copr.fedorainfracloud.org:duxlabs:dux-repo-*' -o \
    -name 'coprdep:copr.fedorainfracloud.org:duxlabs:dux-repo-*' \
  \) -exec rm -rf -- {} + 2>/dev/null || true
if compgen -G '/etc/yum.repos.d/_copr:copr.fedorainfracloud.org:*' >/dev/null; then
  warn "Some COPR repo files still exist under /etc/yum.repos.d:"
  ls -1 /etc/yum.repos.d/_copr:copr.fedorainfracloud.org:* >&2 || true
fi

say "Cleaning greeter/SDDM system leftovers"
rm -rf -- \
  /etc/greetd \
  /var/lib/greetd \
  /var/lib/greeter \
  /var/cache/dms-greeter \
  /etc/sddm \
  /etc/sddm.conf \
  /etc/sddm.conf.rpmsave \
  /etc/sddm.conf.rpmnew \
  /etc/sddm.conf.d \
  /etc/sysconfig/sddm \
  /var/lib/sddm \
  /run/sddm \
  /var/lib/fedora45-setup-hyprland
rm -f -- \
  /etc/pam.d/greetd \
  /etc/pam.d/greetd.rpmsave \
  /etc/pam.d/sddm.rpmsave \
  /etc/pam.d/sddm-autologin.rpmsave \
  /etc/pam.d/sddm-greeter.rpmsave \
  /var/lib/systemd/coredump/core.dms.*

say "Cleaning greeter/SDDM/greetd accounts"
if getent group greeter >/dev/null 2>&1 \
  && id -nG "$TARGET_USER" 2>/dev/null | tr ' ' '\n' | grep -qx greeter; then
  gpasswd -d "$TARGET_USER" greeter || warn "could not remove ${TARGET_USER} from greeter group"
fi
for account in greeter greetd sddm; do
  if getent passwd "$account" >/dev/null 2>&1; then
    if pgrep -u "$account" >/dev/null 2>&1; then
      warn "${account} still has running processes; leaving account in place"
    else
      userdel "$account" || warn "userdel ${account} failed"
    fi
  fi
  if getent group "$account" >/dev/null 2>&1; then
    groupdel "$account" || warn "groupdel ${account} failed"
  fi
done

say "Cleaning DMS SELinux local file contexts"
if command -v semanage >/dev/null 2>&1; then
  for spec in \
    '/usr/bin/dms-greeter' \
    '/var/lib/greeter(/.*)?' \
    '/var/cache/dms-greeter(/.*)?'; do
    semanage fcontext -d "$spec" 2>/dev/null || true
  done
  if semanage fcontext -l -C 2>/dev/null \
    | grep -Eq 'dms-greeter|/var/lib/greeter|/var/cache/dms-greeter'; then
    warn "DMS SELinux local contexts still present:"
    semanage fcontext -l -C 2>/dev/null \
      | grep -E 'dms-greeter|/var/lib/greeter|/var/cache/dms-greeter' >&2 || true
  fi
fi

say "Removing root-owned legacy systemd backup inside user config"
rm -rf -- "$TARGET_HOME"/.config/systemd.root-owned.bak.*

say "Verifying final state"
fail=0
systemctl is-active --quiet gdm.service || { warn "gdm.service is not active"; fail=1; }
systemctl is-enabled --quiet gdm.service || { warn "gdm.service is not enabled"; fail=1; }
dm_target=$(readlink -f /etc/systemd/system/display-manager.service || true)
[[ $dm_target == /usr/lib/systemd/system/gdm.service ]] \
  || { warn "display-manager.service no longer points to gdm.service"; fail=1; }
for pkg in gdm oo7-daemon oo7-portal pam_oo7 xdg-desktop-portal-gtk kitty grim; do
  rpm -q "$pkg" >/dev/null 2>&1 || { warn "critical package missing: ${pkg}"; fail=1; }
done
for pkg in \
  hyprland hyprland-uwsm uwsm hyprcursor hypridle hyprlock hyprpaper \
  hyprpicker hyprpolkitagent hyprsunset quickshell-git dms dms-cli \
  dux-calendar dux-files dux-search xdg-desktop-portal-hyprland matugen \
  greetd dux-greeter sddm sddm-wayland-generic nwg-look \
  Thunar fuzzel wofi wlogout swappy wf-recorder xsel slurp qt5ct qt6ct; do
  if rpm -q "$pkg" >/dev/null 2>&1; then
    warn "package still installed: ${pkg}"
    fail=1
  fi
done
if find /usr/share/wayland-sessions -maxdepth 1 -iname '*hypr*' -print -quit 2>/dev/null \
  | grep -q .; then
  warn "Hyprland wayland-session desktop file still present"
  fail=1
fi
if pgrep -x dfiles >/dev/null 2>&1 || pgrep -x Hyprland >/dev/null 2>&1; then
  warn "Hyprland/dfiles process still running"
  fail=1
fi
if getent passwd greeter >/dev/null 2>&1; then
  warn "greeter account still exists"
  fail=1
fi

if (( fail )); then
  printf '\nCleanup completed with warnings above.\n' >&2
  exit 1
fi
printf '\nRoot cleanup complete. GDM and GNOME critical packages are intact.\n'
