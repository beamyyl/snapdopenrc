#!/bin/sh
# Build and install snapd-openrc for a given (default: the newest) snapd release.
#
#   ./update.sh            update to the newest upstream release if needed
#   ./update.sh 2.79       build that version
#   FORCE=1 ./update.sh    rebuild/reinstall even if already installed
#   DRY_RUN=1 ./update.sh  only check that the patches apply (no build/install)
#
# Run as your normal user (makepkg refuses root); sudo is used for installing.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
pkg="$here/pkg"
die() { echo "update.sh: $*" >&2; exit 1; }
[ "$(id -u)" -ne 0 ] || die "run as a normal user, not root"

ver=${1:-}
if [ -z "$ver" ]; then
    ver=$(git ls-remote --tags --refs https://github.com/snapcore/snapd |
          sed -n 's|.*refs/tags/\([0-9][0-9.]*\)$|\1|p' | sort -V | tail -1)
    [ -n "$ver" ] || die "cannot determine the latest snapd release"
fi
cur=$(sed -n 's/^pkgver=//p' "$pkg/PKGBUILD")
inst=$(pacman -Q snapd-openrc 2>/dev/null | awk '{print $2}' | sed 's/-[0-9.]*$//') || true
echo ">> upstream: $ver   PKGBUILD: $cur   installed: ${inst:-none}"
if [ "$ver" = "${inst:-}" ] && [ "${FORCE:-0}" != 1 ]; then
    echo ">> already up to date (FORCE=1 to rebuild)"
    exit 0
fi

# the compat layer is developed in compat/, the package ships a copy
cp "$here/compat/snapd-compat" "$pkg/snapd-compat"

cd "$pkg"
cp PKGBUILD PKGBUILD.bak
restore() { [ -f PKGBUILD.bak ] && mv -f PKGBUILD.bak PKGBUILD; }
trap 'restore' EXIT
if [ "$ver" != "$cur" ]; then
    sed -i -e "s/^pkgver=.*/pkgver=$ver/" -e "s/^pkgrel=.*/pkgrel=1/" PKGBUILD
    updpkgsums >/dev/null
fi

# 1) fetch, extract and apply the patches (fast; fails early if a patch no longer applies)
echo ">> preparing sources (applying patches)"
if ! makepkg -Cof --noconfirm; then
    cat >&2 <<EOF

update.sh: preparing snapd $ver failed, most likely a patch no longer applies.
  Look at the *.rej files in $pkg/src/snapd-$ver, fix the source by hand and
  regenerate the patch, or stay on $cur (nothing was installed, PKGBUILD restored).
EOF
    exit 1
fi

if [ "${DRY_RUN:-0}" = 1 ]; then
    echo ">> DRY_RUN: patches apply cleanly to $ver; not building/installing (PKGBUILD restored)"
    exit 0
fi

# 2) build + package from the prepared tree (-e: don't re-extract)
echo ">> building"
makepkg -ef --noconfirm
rm -f PKGBUILD.bak   # build succeeded: keep the new version in PKGBUILD
trap - EXIT

pkgfile=$(ls -t snapd-openrc-"$ver"-*.pkg.tar.zst | head -1)
echo ">> installing $pkgfile"
if pacman -Qq | grep -qx -e snapd -e snapd-dinit; then
    # replacing snapd or snapd-dinit: let pacman ask about the conflict
    sudo pacman -U "$pkgfile"
else
    sudo pacman -U --noconfirm "$pkgfile"
fi

# refresh the GTK/cursor theme mirror for snaps once now. Whether it also runs
# at boot is left as you set it (sudo rc-update add/del snapd-themes default).
if [ -x /usr/lib/snapd/compat/snapd-theme-sync ]; then
    sudo /usr/lib/snapd/compat/snapd-theme-sync --force >/dev/null 2>&1 || true
fi
if sudo rc-service snapd status >/dev/null 2>&1; then
    echo ">> restarting snapd"
    sudo rc-service snapd restart
fi
if [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "$XDG_RUNTIME_DIR/openrc" ] &&
   rc-service -U snapd.session-agent status >/dev/null 2>&1; then
    rc-service -U snapd.session-agent restart >/dev/null 2>&1 || true
fi
echo ">> snapd-openrc $ver installed"
