#!/bin/sh
# First-time install of snapd-openrc on Gentoo + OpenRC:
# installs build dependencies via emerge, fetches the newest upstream snapd
# release (or the version given), applies the patches in pkg/, builds and
# installs snapd-openrc, and enables the system and user OpenRC services.
#
#   ./install-gentoo.sh           newest snapd release
#   ./install-gentoo.sh 2.78      a specific version
#
# Run as your normal user; sudo is used where root is needed.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
die() { echo "install-gentoo.sh: $*" >&2; exit 1; }
[ "$(id -u)" -ne 0 ] || die "run as a normal user, not root"
command -v openrc-run >/dev/null || die "OpenRC not found (only OpenRC is supported by the service files)"
[ -e /run/openrc/softlevel ] || die "this system is not running OpenRC"
[ -n "${XDG_RUNTIME_DIR:-}" ] || die "XDG_RUNTIME_DIR is unset (run this from your desktop/login session)"
command -v emerge >/dev/null || die "emerge not found (this script is for Gentoo)"

echo ">> installing build and runtime dependencies via emerge"
if [ -d /etc/portage/package.use ] && [ ! -f /etc/portage/package.use/snapd ]; then
    echo "sys-fs/squashfs-tools lzma zstd lz4 lzo" | sudo tee /etc/portage/package.use/snapd >/dev/null
fi
sudo emerge --noreplace --quiet-build \
    dev-lang/go \
    sys-libs/libseccomp \
    sys-libs/libcap \
    sys-fs/xfsprogs \
    dev-python/docutils \
    sys-apps/apparmor \
    dev-build/autoconf-archive \
    sys-devel/m4 \
    sys-fs/squashfs-tools \
    sys-apps/util-linux

# a polkit agent is needed for password prompts from snap-store / "snap install" without sudo
if ! ls /usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1 \
        /usr/libexec/polkit-gnome-authentication-agent-1 \
        /usr/lib/polkit-kde-authentication-agent-1 \
        /usr/libexec/polkit-kde-authentication-agent-1 \
        /usr/lib/mate-polkit/polkit-mate-authentication-agent-1 \
        /usr/bin/lxqt-policykit-agent >/dev/null 2>&1; then
    sudo emerge --noreplace --quiet-build gnome-extra/polkit-gnome || true
fi

# fetch + patch + build + install (shared with update-gentoo.sh)
FORCE=1 "$here/update-gentoo.sh" "$@"

echo ">> enabling services"
for s in snapd snapd-services; do
    sudo rc-update add "$s" default >/dev/null
    sudo rc-service -N "$s" start
done

echo ">> enabling user services for $(id -un)"
mkdir -p "${XDG_CONFIG_HOME:-$HOME/.config}/rc/runlevels/default"
rc-update -U add snapd.session-agent default >/dev/null
rc-update -U add snapd-user-services default >/dev/null
if [ -d "$XDG_RUNTIME_DIR/openrc" ]; then
    rc-service -U snapd.session-agent start >/dev/null 2>&1 || true
    rc-service -U snapd-user-services start >/dev/null 2>&1 || true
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

echo ">> making GTK and cursor themes available to snaps"
sudo rc-update add snapd-themes default >/dev/null
sudo rc-service snapd-themes restart >/dev/null 2>&1 || true

cat <<EOF

snapd is installed. Try:  sudo snap install hello-world && hello-world
Open a new terminal so /var/lib/snapd/snap/bin is in PATH (log out and back in
for app menu entries). Installed another shell later? Run $here/shellpath.sh add
Added a GTK or cursor theme? It reaches snaps at the next boot, or now with:
                          sudo /usr/lib/snapd/compat/snapd-theme-sync
Update later with:        $here/update-gentoo.sh
Other users of this machine enable their snap user services once with:
                          rc-update -U add snapd.session-agent default
                          rc-update -U add snapd-user-services default
EOF
