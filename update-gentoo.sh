#!/bin/sh
# Build and install snapd-openrc on Gentoo for a given (default: newest) snapd release.
#
#   ./update-gentoo.sh            update to the newest upstream release if needed
#   ./update-gentoo.sh 2.78       build that version
#   FORCE=1 ./update-gentoo.sh    rebuild/reinstall even if already installed
#   DRY_RUN=1 ./update-gentoo.sh  only check that the patches apply (no build/install)
#
# Run as your normal user; sudo is used for installing.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
pkg="$here/pkg"
build="$here/build-gentoo"
state_dir="/var/lib/snapd-openrc"
die() { echo "update-gentoo.sh: $*" >&2; exit 1; }
[ "$(id -u)" -ne 0 ] || die "run as a normal user, not root"

ver=${1:-}
if [ -z "$ver" ]; then
    ver=$(git ls-remote --tags --refs https://github.com/snapcore/snapd |
          sed -n 's|.*refs/tags/\([0-9][0-9.]*\)$|\1|p' | sort -V | tail -1)
    [ -n "$ver" ] || die "cannot determine the latest snapd release"
fi

inst=""
[ -f "$state_dir/version" ] && inst=$(cat "$state_dir/version" 2>/dev/null || true)
echo ">> upstream: $ver   installed: ${inst:-none}"
if [ "$ver" = "${inst:-}" ] && [ "${FORCE:-0}" != 1 ]; then
    echo ">> already up to date (FORCE=1 to rebuild)"
    exit 0
fi

# the compat layer is developed in compat/, the package ships a copy
cp "$here/compat/snapd-compat" "$pkg/snapd-compat"

rm -rf "$build"
mkdir -p "$build/src" "$build/destdir"

tarball="snapd_${ver}.vendor.tar.xz"
url="https://github.com/snapcore/snapd/releases/download/${ver}/${tarball}"
echo ">> downloading $url"
if command -v curl >/dev/null 2>&1; then
    curl -fL -o "$build/$tarball" "$url"
elif command -v wget >/dev/null 2>&1; then
    wget -O "$build/$tarball" "$url"
else
    die "neither curl nor wget found"
fi

echo ">> extracting $tarball"
tar -xf "$build/$tarball" -C "$build/src"
srcdir="$build/src/snapd-$ver"
[ -d "$srcdir" ] || die "expected directory $srcdir not found"

echo ">> preparing sources (applying patches)"
cd "$srcdir"
for p in "$pkg"/*.patch; do
    [ -f "$p" ] || continue
    echo "   applying $(basename "$p")"
    if ! patch -p1 --fuzz=0 -i "$p"; then
        cat >&2 <<EOF

update-gentoo.sh: preparing snapd $ver failed, most likely a patch no longer applies.
  Look at the *.rej files in $srcdir, fix the source by hand and
  regenerate the patch (nothing was installed).
EOF
        exit 1
    fi
done

# snap-mgmt is a shell script calling systemctl directly
sed -i '0,/^set -e/s||set -e\nPATH=/usr/lib/snapd/compat:$PATH|' cmd/snap-mgmt/snap-mgmt.sh.in
grep -q '^PATH=/usr/lib/snapd/compat' cmd/snap-mgmt/snap-mgmt.sh.in

if [ "${DRY_RUN:-0}" = 1 ]; then
    echo ">> DRY_RUN: patches apply cleanly to $ver; not building/installing"
    exit 0
fi

echo ">> building snapd $ver"
unset GO111MODULE
export CGO_ENABLED="1"
export CGO_CFLAGS="${CFLAGS:-}"
export CGO_CPPFLAGS="${CPPFLAGS:-}"
export CGO_CXXFLAGS="${CXXFLAGS:-}"
export CGO_LDFLAGS="${LDFLAGS:-}"

cat >"$build/snapd.defines.mk" <<__DEFINES__
prefix = /usr
bindir = /usr/bin
sbindir = /usr/sbin
libexecdir = /usr/lib
mandir = /usr/share/man
datadir = /usr/share
localstatedir = /var
sharedstatedir = /var/lib
unitdir = /usr/lib/systemd/system
builddir = $build/_go_build
with_core_bits = 0
with_alt_snap_mount_dir = 1
with_apparmor = 1
with_testkeys = 0
with_vendor = 1
with_static_pie = 0
EXTRA_GO_BUILD_FLAGS = -trimpath
EXTRA_GO_LDFLAGS = -w -s
__DEFINES__

./mkversion.sh "${ver}-1"

make -f packaging/snapd.mk SNAPD_DEFINES_DIR="$build"

make -C data \
    BINDIR=/bin \
    LIBEXECDIR=/usr/lib \
    SYSTEMDSYSTEMUNITDIR=/usr/lib/systemd/system \
    USE_CANONICAL_SNAP_MOUNT_DIR=false \
    USE_ALT_SNAP_MOUNT_DIR=true \
    SNAPD_ENVIRONMENT_FILE=/etc/default/snapd

cd cmd
autoreconf -i -f
./configure \
    --prefix=/usr \
    --sysconfdir=/etc \
    --localstatedir=/var \
    --libexecdir=/usr/lib/snapd \
    --with-snap-mount-dir=/var/lib/snapd/snap \
    --enable-apparmor \
    --enable-merged-usr
make -j"$(nproc)"
cd "$srcdir"

echo ">> staging into $build/destdir"
pkgdir="$build/destdir"

install -Dm644 data/completion/bash/snap "$pkgdir/usr/share/bash-completion/completions/snap"
install -Dm644 data/completion/bash/complete.sh "$pkgdir/usr/lib/snapd/complete.sh"
install -Dm644 data/completion/bash/etelpmoc.sh "$pkgdir/usr/lib/snapd/etelpmoc.sh"
install -Dm644 data/completion/zsh/_snap "$pkgdir/usr/share/zsh/site-functions/_snap"

make -C data/ install \
    DBUSSERVICESDIR=/usr/share/dbus-1/services \
    BINDIR=/usr/bin \
    SYSTEMDSYSTEMUNITDIR=/usr/lib/systemd/system \
    USE_CANONICAL_SNAP_MOUNT_DIR=false \
    USE_ALT_SNAP_MOUNT_DIR=true \
    DESTDIR="$pkgdir"

make -C cmd install DESTDIR="$pkgdir/"

make -f packaging/snapd.mk \
    SNAPD_DEFINES_DIR="$build" \
    DESTDIR="$pkgdir" \
    install

install -m 644 -D "data/info" "$pkgdir/usr/lib/snapd/info"
install -m 644 -D "NEWS.md" "$pkgdir/usr/share/doc/snapd/NEWS.md"

rm -rf "$pkgdir/var/cache/snapd"
rm -rf "$pkgdir/var/lib/snapd/snap/README"
rm -rf "$pkgdir/var/lib/snapd/state.json"
rm -rf "$pkgdir/var/lib/snapd/system-key"
rm -f "$pkgdir/usr/lib/snapd/snapd.core-fixup.sh"
rm -f "$pkgdir/usr/bin/ubuntu-core-launcher"
rm -f "$pkgdir/usr/lib/snapd/system-shutdown"
rm -f "$pkgdir/usr/lib/systemd/system/snapd.failure.service"
rm -f "$pkgdir/usr/lib/systemd/system/snapd.aa-prompt-listener.service"
rm -f "$pkgdir/usr/lib/systemd/user/snapd.aa-prompt-ui.service"
rm -f "$pkgdir/usr/share/dbus-1/services/io.snapcraft.Prompt.service"
rm -f "$pkgdir/usr/lib/systemd/system/snapd.gpio-chardev-setup.target"

# --- non-systemd support (OpenRC) ----------------------------------------
install -Dm755 "$pkg/snapd-compat" "$pkgdir/usr/lib/snapd/compat/snapd-compat"
install -Dm755 "$pkg/snapd-run" "$pkgdir/usr/lib/snapd/compat/snapd-run"
for t in systemctl systemd-run systemd-mount systemd-detect-virt journalctl; do
    ln -s snapd-compat "$pkgdir/usr/lib/snapd/compat/$t"
done
install -Dm755 "$pkg/snapd.initd" "$pkgdir/etc/init.d/snapd"
install -Dm755 "$pkg/snapd-mounts.initd" "$pkgdir/etc/init.d/snapd-mounts"
install -Dm755 "$pkg/snapd-services.initd" "$pkgdir/etc/init.d/snapd-services"
install -Dm755 "$pkg/snapd-themes.initd" "$pkgdir/etc/init.d/snapd-themes"
install -Dm755 "$pkg/snapd-theme-sync" "$pkgdir/usr/lib/snapd/compat/snapd-theme-sync"
install -Dm755 "$pkg/snap-cursor-path" "$pkgdir/usr/lib/snapd/snap-cursor-path"

# per-user services (openrc --user)
install -Dm755 "$pkg/snapd.session-agent.user.initd" "$pkgdir/etc/user/init.d/snapd.session-agent"
install -Dm755 "$pkg/snapd-user-services.user.initd" "$pkgdir/etc/user/init.d/snapd-user-services"

# polkit agent for OpenRC user session
install -Dm755 "$pkg/snapd-polkit-agent" "$pkgdir/usr/lib/snapd/compat/snapd-polkit-agent"
install -Dm755 "$pkg/snapd-polkit-agent-login" "$pkgdir/usr/lib/snapd/compat/snapd-polkit-agent-login"
install -Dm755 "$pkg/snapd-polkit-agent.user.initd" "$pkgdir/etc/user/init.d/snapd-polkit-agent"
install -Dm644 "$pkg/snapd-polkit-agent.desktop" "$pkgdir/etc/xdg/autostart/snapd-polkit-agent.desktop"

install -dm755 "$pkgdir/etc/systemd/system" "$pkgdir/etc/systemd/user"
ln -s /var/lib/snapd/snap "$pkgdir/snap"

echo ">> installing to /"
sudo chown -R root:root "$pkgdir"
sudo mkdir -p "$state_dir"
(cd "$pkgdir" && find . -mindepth 1 \( -type f -o -type l \) | sed 's|^\./|/|' | sort) | sudo tee "$state_dir/manifest" >/dev/null
printf '%s\n' "$ver" | sudo tee "$state_dir/version" >/dev/null
sudo cp -a "$pkgdir/." /

sudo chmod 111 /var/lib/snapd/void 2>/dev/null || true
if command -v setcap >/dev/null 2>&1 && [ -f /usr/lib/snapd/snap-confine.v2-only.caps ]; then
    sudo setcap -q - /usr/lib/snapd/snap-confine < /usr/lib/snapd/snap-confine.v2-only.caps || true
fi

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
