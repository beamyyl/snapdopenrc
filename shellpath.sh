#!/bin/sh
# Put snap apps (/var/lib/snapd/snap/bin) on PATH in every installed shell,
# including non-login shells (new terminal tabs), which never read /etc/profile.
#
#   ./shellpath.sh add       configure all installed shells (install.sh runs this)
#   ./shellpath.sh remove    undo it (uninstall.sh runs this)
#   ./shellpath.sh status    show what is configured
#
# Re-run "add" after installing a new shell. Safe to run repeatedly.
# ROOT=/some/dir puts all files under that directory instead (for testing).
set -eu

ROOT=${ROOT:-}
BIN=/var/lib/snapd/snap/bin
PROFILE=/etc/profile.d/snapd.sh          # shipped by the package (sh syntax)
FISH=/usr/share/fish/vendor_conf.d/snapd.fish   # shipped by the package
BEGIN="# >>> snapd-openrc PATH >>>"
END="# <<< snapd-openrc PATH <<<"

# elvish has no system-wide rc file, so it is configured for the invoking user
user_home=$HOME
if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ]; then
    user_home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
fi

have() { command -v "$1" >/dev/null 2>&1; }
# run as root only when needed (files under ROOT or $HOME don't need it)
priv() {
    if [ "$(id -u)" -eq 0 ] || [ -n "$ROOT" ]; then "$@"; else sudo "$@"; fi
}

# put_file PATH CONTENT: owns the whole file
put_file() {
    f="$ROOT$1"
    if [ -f "$f" ] && [ "$(cat "$f")" = "$2" ]; then return 0; fi
    priv mkdir -p "$(dirname "$f")"
    printf '%s\n' "$2" | priv tee "$f" >/dev/null
}

# put_block PATH CONTENT [user]: adds/replaces a marked block in a shared file
put_block() {
    f="$ROOT$1"; run=priv; [ "${3:-}" = user ] && run=""
    $run mkdir -p "$(dirname "$f")"
    [ -f "$f" ] || $run touch "$f"
    tmp=$(mktemp)
    sed "/^$BEGIN\$/,/^$END\$/d" "$f" > "$tmp"
    printf '%s\n%s\n%s\n' "$BEGIN" "$2" "$END" >> "$tmp"
    if ! cmp -s "$tmp" "$f"; then $run cp "$tmp" "$f"; fi
    rm -f "$tmp"
}

drop_block() {
    f="$ROOT$1"; run=priv; [ "${2:-}" = user ] && run=""
    [ -f "$f" ] && grep -qxF "$BEGIN" "$f" || return 0
    tmp=$(mktemp)
    sed "/^$BEGIN\$/,/^$END\$/d" "$f" > "$tmp"
    $run cp "$tmp" "$f"; rm -f "$tmp"
    # remove the file again if we created it and it is now empty
    [ -s "$f" ] || $run rm -f "$f"
}

has_block() { [ -f "$ROOT$1" ] && grep -qxF "$BEGIN" "$ROOT$1"; }

# --- per-shell snippets ------------------------------------------------------
SH_SNIPPET="[ -r $PROFILE ] && . $PROFILE"
ZSH_SNIPPET="[[ -r $PROFILE ]] && emulate sh -c '. $PROFILE'"
CSH_SNIPPET="if ( -d $BIN ) then
    if ( \" \$path \" !~ \"* $BIN *\" ) set path = ( \$path $BIN )
endif"
NU_SNIPPET="\$env.PATH = (\$env.PATH | split row (char esep) | append '$BIN' | uniq)"
XONSH_SNIPPET="if '$BIN' not in \$PATH:
    \$PATH.append('$BIN')"
ELVISH_SNIPPET="if (not (has-value \$paths $BIN)) { set paths = [\$@paths $BIN] }"

bash_target() {
    # Artix: /etc/bash/bashrc sources /etc/bash/bashrc.d/*.bashrc; Arch: /etc/bash.bashrc
    if [ -d "$ROOT/etc/bash/bashrc.d" ]; then echo dropin:/etc/bash/bashrc.d/snapd.bashrc
    else echo block:/etc/bash.bashrc; fi
}
nu_dir() {
    # nushell autoloads every *.nu in its vendor autoload dirs
    d=$(nu -n --no-std-lib -c '$nu.vendor-autoload-dirs | where ($it | str starts-with "/usr/share") | first' 2>/dev/null) || d=""
    echo "${d:-/usr/share/nushell/vendor/autoload}"
}

cmd_add() {
    found=""
    for s in sh dash ksh mksh oksh yash; do have "$s" && found="$found $s"; done
    echo ">> login shells ($found ): $PROFILE (from the package)"

    if have bash; then
        t=$(bash_target)
        case "$t" in
            dropin:*) put_file "${t#dropin:}" "$SH_SNIPPET" ;;
            block:*)  put_block "${t#block:}" "$SH_SNIPPET" ;;
        esac
        echo ">> bash:   ${t#*:}"
    fi
    if have zsh; then
        put_block /etc/zsh/zshenv "$ZSH_SNIPPET"     # read by every zsh, login or not
        echo ">> zsh:    /etc/zsh/zshenv"
    fi
    if have fish; then
        echo ">> fish:   $FISH (from the package)"
    fi
    if have tcsh || have csh; then
        put_block /etc/csh.cshrc "$CSH_SNIPPET"      # read by every tcsh/csh
        echo ">> tcsh:   /etc/csh.cshrc"
    fi
    if have nu; then
        d=$(nu_dir); put_file "$d/snapd.nu" "$NU_SNIPPET"
        echo ">> nu:     $d/snapd.nu"
    fi
    if have xonsh; then
        put_file /etc/xonsh/rc.d/snapd.xsh "$XONSH_SNIPPET"
        echo ">> xonsh:  /etc/xonsh/rc.d/snapd.xsh"
    fi
    if have elvish; then
        put_block "$user_home/.config/elvish/rc.elv" "$ELVISH_SNIPPET" user
        echo ">> elvish: $user_home/.config/elvish/rc.elv (this user only; elvish has no system rc)"
    fi
    echo ">> new shells will find snap apps; already open ones need restarting"
}

cmd_remove() {
    priv rm -f "$ROOT/etc/bash/bashrc.d/snapd.bashrc" "$ROOT/etc/xonsh/rc.d/snapd.xsh" \
        "$ROOT/usr/share/nushell/vendor/autoload/snapd.nu"
    have nu && priv rm -f "$ROOT$(nu_dir)/snapd.nu"
    for f in /etc/bash.bashrc /etc/zsh/zshenv /etc/csh.cshrc; do drop_block "$f"; done
    drop_block "$user_home/.config/elvish/rc.elv" user
    echo ">> shell PATH setup removed"
}

cmd_status() {
    for f in /etc/bash/bashrc.d/snapd.bashrc /etc/xonsh/rc.d/snapd.xsh /usr/share/nushell/vendor/autoload/snapd.nu; do
        [ -f "$ROOT$f" ] && echo "file   $f"
    done
    for f in /etc/bash.bashrc /etc/zsh/zshenv /etc/csh.cshrc "$user_home/.config/elvish/rc.elv"; do
        has_block "$f" && echo "block  $f"
    done
    return 0
}

case "${1:-}" in
    add) cmd_add ;;
    remove) cmd_remove ;;
    status) cmd_status ;;
    *) sed -n '2,10p' "$0"; exit 2 ;;
esac
