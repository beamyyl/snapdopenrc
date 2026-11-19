#!/bin/sh
# First-time install of snapd on a non-systemd Arch-based system (Artix + OpenRC):
# fetches the newest upstream snapd release (or the version given), applies the
# patches in pkg/, builds the package, installs it and enables the services.
#
#   ./install.sh           newest snapd release
#   ./install.sh 2.78      a specific version
#
# Run as your normal user; sudo is used where root is needed.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
die() { echo "install.sh: $*" >&2; exit 1; }
[ "$(id -u)" -ne 0 ] || die "run as a normal user, not root"
command -v openrc-run >/dev/null || die "OpenRC not found (only OpenRC is supported by the service files)"
[ -e /run/openrc/softlevel ] || die "this system is not running OpenRC"
[ -n "${XDG_RUNTIME_DIR:-}" ] || die "XDG_RUNTIME_DIR is unset (run this from your desktop/login session)"

echo ">> installing build dependencies"
sudo pacman -S --needed --noconfirm base-devel git pacman-contrib go go-tools libseccomp libcap \
    xfsprogs python-docutils apparmor autoconf-archive m4 squashfs-tools python util-linux

# a polkit agent is needed for password prompts from snap-store / "snap install" without sudo
if ! ls /usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1 /usr/lib/polkit-kde-authentication-agent-1 \
        /usr/lib/mate-polkit/polkit-mate-authentication-agent-1 /usr/bin/lxqt-policykit-agent >/dev/null 2>&1; then
    sudo pacman -S --needed --noconfirm polkit-gnome
fi

if pacman -Qq | grep -qx snapd; then
    echo ">> a plain 'snapd' package is installed; it will be replaced by snapd-openrc"
fi

# fetch + patch + build + install (shared with update.sh)
FORCE=1 "$here/update.sh" "$@"

echo ">> enabling services"
for s in snapd snapd-services; do
    sudo rc-update add "$s" default >/dev/null
    sudo rc-service -N "$s" start
done

# per-user parts: started at every login by pam_openrc (user.$USER) once
# enabled in this user's runlevel; other users run the two rc-update lines
# themselves. Start them now too if this session already has a user OpenRC.
echo ">> enabling user services for $(id -un)"
# the runlevel dirs only appear with the first user session (openrc-user.sh)
mkdir -p "${XDG_CONFIG_HOME:-$HOME/.config}/rc/runlevels/default"
rc-update -U add snapd.session-agent default >/dev/null
rc-update -U add snapd-user-services default >/dev/null
if [ -d "$XDG_RUNTIME_DIR/openrc" ]; then
    rc-service -U snapd.session-agent start >/dev/null 2>&1 || true
    rc-service -U snapd-user-services start >/dev/null 2>&1 || true
    # polkit agent for the OpenRC user session (normally started by XDG autostart at login)
    if [ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]; then
        /usr/lib/snapd/compat/snapd-polkit-agent-login || true
    fi
else
    echo "   (no user OpenRC session yet: they start at your next login)"
fi
if grep -qs '^[^#]*rc_autostart_user=["'"'"']*[Nn][Oo]' /etc/rc.conf ||
   ! grep -qs '^[^#]*pam_openrc' /etc/pam.d/system-login; then
    echo "   WARNING: pam_openrc does not start user services at login on this system"
    echo "   (rc_autostart_user in /etc/rc.conf, pam_openrc.so in /etc/pam.d/system-login)."
fi

echo ">> adding snap apps to PATH for the installed shells"
"$here/shellpath.sh" add

echo ">> waiting for snapd"
sudo snap wait system seed.loaded

# host GTK + cursor themes for snap apps: synced once at every boot (in the
# default runlevel, after all filesystems are mounted read-write) and now
echo ">> making GTK and cursor themes available to snaps"
sudo rc-update add snapd-themes default >/dev/null
sudo rc-service snapd-themes restart >/dev/null 2>&1 || true

cat <<EOF

snapd is installed. Try:  sudo snap install hello-world && hello-world
Open a new terminal so /var/lib/snapd/snap/bin is in PATH (log out and back in
for app menu entries). Installed another shell later? Run $here/shellpath.sh add
Added a GTK or cursor theme? It reaches snaps at the next boot, or now with:
                          sudo /usr/lib/snapd/compat/snapd-theme-sync
Update later with:        $here/update.sh
Other users of this machine enable their snap user services once with:
                          rc-update -U add snapd.session-agent default
                          rc-update -U add snapd-user-services default
EOF
