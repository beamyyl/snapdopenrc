#!/bin/sh
# Completely remove snapd-openrc on Gentoo: every installed snap (apps, runtimes,
# bases, the snapd snap), their system data, the installed files and the compat
# layer's state.
#
#   ./uninstall-gentoo.sh                 asks before doing anything
#   ./uninstall-gentoo.sh -y              no questions (keeps users' ~/snap)
#   ./uninstall-gentoo.sh --purge-home    also delete ~/snap of every user
#
# Run as your normal user; sudo is used where root is needed.
set -u

yes=0; purge_home=ask
for a in "$@"; do
    case "$a" in
        -y|--yes) yes=1 ;;
        --purge-home) purge_home=1 ;;
        --keep-home) purge_home=0 ;;
        -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
        *) echo "uninstall-gentoo.sh: unknown option $a" >&2; exit 2 ;;
    esac
done
[ "$(id -u)" -ne 0 ] || { echo "uninstall-gentoo.sh: run as a normal user, not root" >&2; exit 1; }

ask() {
    [ "$yes" = 1 ] && return 0
    printf '%s [y/N] ' "$1"; read -r r; case "$r" in [yY]*) return 0 ;; *) return 1 ;; esac
}

have_snapd=0
if command -v snap >/dev/null && sudo rc-service snapd status >/dev/null 2>&1; then
    have_snapd=1
fi

echo "This removes snapd and ALL installed snaps:"
[ "$have_snapd" = 1 ] && snap list 2>/dev/null | awk 'NR>1 {print "  - " $1}'
ask "Continue?" || { echo "aborted"; exit 1; }

homes=$(awk -F: '$3 >= 1000 && $3 < 60000 && $6 != "" {print $6}' /etc/passwd)
if [ "$purge_home" = ask ]; then
    purge_home=0
    if [ "$yes" != 1 ]; then
        printf 'Also delete per-user snap data (~/snap) for all users? [y/N] '
        read -r r; case "$r" in [yY]*) purge_home=1 ;; esac
    fi
fi

# 1) per-user parts
if [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "$XDG_RUNTIME_DIR/openrc" ]; then
    rc-service -U snapd-user-services stop >/dev/null 2>&1 || true
    rc-service -U snapd.session-agent stop >/dev/null 2>&1 || true
    rc-service -U snapd-polkit-agent stop >/dev/null 2>&1 || true
fi
rc-update -U del snapd-user-services default >/dev/null 2>&1 || true
rc-update -U del snapd.session-agent default >/dev/null 2>&1 || true
rc-update -U del snapd-polkit-agent default >/dev/null 2>&1 || true

# 2) remove snaps through snapd
if [ "$have_snapd" = 1 ]; then
    echo ">> removing snaps"
    while :; do
        left=$(snap list 2>/dev/null | awk 'NR>1 && $1 != "snapd" {print $1}')
        [ -n "$left" ] || break
        progress=0
        for s in $(snap list 2>/dev/null | awk 'NR>1 && $1 != "snapd" && $6 !~ /base|core/ {print $1}') $left; do
            snap list "$s" >/dev/null 2>&1 || continue
            if sudo snap remove --purge "$s" >/dev/null 2>&1; then
                echo "   removed $s"; progress=1
            fi
        done
        if [ "$progress" = 0 ]; then
            echo "   could not remove: $left (left for snap-mgmt --purge)"
            break
        fi
    done
    sudo snap remove --purge snapd >/dev/null 2>&1 && echo "   removed snapd (snap)"
fi

# 3) stop/disable services and remove installed files
echo ">> stopping services and removing snapd-openrc"
for s in snapd-themes snapd-services snapd snapd-mounts; do
    sudo rc-service "$s" stop >/dev/null 2>&1 || true
    sudo rc-update del "$s" default >/dev/null 2>&1 || true
done

if [ -x /usr/lib/snapd/snap-mgmt ]; then
    sudo /usr/lib/snapd/snap-mgmt --purge || true
fi

state_dir="/var/lib/snapd-openrc"
if [ -f "$state_dir/manifest" ]; then
    while IFS= read -r f; do
        [ -n "$f" ] && sudo rm -f "$f"
    done < "$state_dir/manifest"
    sudo rm -rf "$state_dir"
fi

here=$(cd "$(dirname "$0")" && pwd)
[ -x "$here/shellpath.sh" ] && "$here/shellpath.sh" remove

# 4) leftovers
echo ">> cleaning up leftovers"
for m in $(awk '$2 ~ "^/var/lib/snapd|^/snap/|^/var/snap" {print $2}' /proc/mounts | sort -r); do
    sudo umount -l "$m" 2>/dev/null || true
done
sudo rm -rf /var/lib/snapd /var/snap /var/cache/snapd /var/log/snapd-compat \
    /var/log/snapd.log /var/log/snapd-mounts.log /var/log/snapd-services.log /var/log/snapd-themes.log \
    /run/snapd /run/snapd-compat /run/snapd.socket /run/snapd-snap.socket
[ -L /snap ] && sudo rm -f /snap
[ -d /snap ] && sudo rmdir /snap 2>/dev/null || true

if [ "$purge_home" = 1 ]; then
    for h in $homes; do
        [ -d "$h/snap" ] && sudo rm -rf "$h/snap"
    done
fi

echo ">> snapd-openrc removed"
