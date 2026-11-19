# snapd-openrc

snapd 2.78 (AUR `snapd` PKGBUILD) ported to run without systemd, for Artix + OpenRC (0.60 or newer, for user services).

Build/install: `makepkg -Csi` here, then `sudo rc-update add snapd default && sudo rc-update add snapd-services default`,
and as each user that uses snaps `rc-update -U add snapd.session-agent default && rc-update -U add snapd-user-services default`.
Always build with `-C`: the Go build directory is not rebuilt otherwise.

## How it works

- `0001-use-snapd-compat-tools.patch`: snapd execs `/usr/lib/snapd/compat/{systemctl,systemd-run,systemd-mount,systemd-detect-virt,journalctl}`
  instead of the systemd tools. It also moves transient units out of `/run/systemd/system`, because that directory makes software believe systemd is PID 1.
- `0002-compat-app-tracking-cgroup.patch`: without systemd, `snap run` skips the D-Bus transient-scope request. snap-confine then creates
  `/sys/fs/cgroup/<session>/snapd-compat/snap.<snap>.<app>-<uuid>.scope` (under the caller's elogind session cgroup, so logind and polkit still see the app as part of the login session; without that, GUI apps like snap-store get "polkit error: Authorization requires interaction" / 401 login-required when installing) and joins it, using the privileges it already has. Device cgroup filtering and refresh app-awareness keep working.
- `snapd-compat` (Python): emulates the systemctl subset snapd uses, working from the unit files snapd writes in `/etc/systemd/system`:
  - `.mount` units become plain `mount`/`umount`.
  - `.service` units get a per-service supervisor with restart policy, ExecStop/ExecStopPost, kill modes, a cgroup in `/sys/fs/cgroup/snapd-compat/<unit>` and logs in `/var/log/snapd-compat/*.jsonl` (read by `snap logs`).
  - `.timer` units with OnCalendar are supported at minute resolution.
  - Enable/disable uses the usual `*.wants` symlinks.
  - `snapd.service`/`snapd.socket` are forwarded to the host init (rc-service, dinitctl, sv or s6-rc; whichever is running wins).
    `rc-service` has no `--no-wait`, so restarts and non-blocking calls run it detached and outside the caller's cgroup.
    That way snapd can restart itself.
- `0003-session-agent-no-idle-exit.patch`: the session agent (`snap userd --agent`) exits after 30 s idle, expecting socket
  activation to bring it back. It now only does that when it really was socket-activated.
- `systemctl --user` is handled by the same shim, driven by the user's OpenRC instance (`openrc --user`, forwarded with `rc-service --user`).
  State is in `$XDG_RUNTIME_DIR/snapd-compat` and logs are in `~/.local/state/snapd-compat`. There are no cgroups
  (they are not delegated to users), so processes are tracked by process group instead.
- OpenRC services in `/etc/init.d` all run in `/`, as under systemd. Some hooks rely on that: mesa-2604 uses `#!bin/sh`.
  All of them go in the `default` runlevel, which starts only after the `boot` runlevel has mounted everything read-write.
  - `snapd-mounts` mounts enabled snaps at boot (`need localmount`).
  - `snapd` runs the daemon under `supervise-daemon`, which respawns it without limit (snapd exits to restart itself).
    Standby is disabled because there is no socket activation. The log is `/var/log/snapd.log`.
  - `snapd-services` starts enabled snap services and timers at boot and stops them at shutdown, before snapd.
- User services are in `/etc/user/init.d`. OpenRC has no system-wide user runlevel, so each user enables them once
  (`install.sh` does it for you). `rc-update -U add` only works once `~/.config/rc/runlevels/default` exists, and OpenRC
  creates that at the first user session, so `install.sh` creates it first.
  pam_openrc (in Artix's `system-login`) starts `user.$USER` at login and stops it at the last logout. That starts the runlevel:
  - `snapd.session-agent` runs the agent (logs to `$XDG_RUNTIME_DIR/snapd-session-agent.log`);
  - `snapd-user-services` starts user daemons at login and stops them at logout.
  Both `want dbus`, the session bus user service from dbus-openrc. OpenRC drops `DBUS_SESSION_BUS_ADDRESS` from the
  service environment, so the scripts default it to `$XDG_RUNTIME_DIR/bus`.

- `snapd-polkit-agent`: `user.$USER` opens its own PAM/elogind session (PAM service `openrc-user`), separate from the
  graphical one. The user services run in it, and so does everything they start or D-Bus activates. The desktop's
  polkit agent only covers the graphical session, so polkit can't ask for a password there. snap-store then shows
  "Something went wrong", and snapd logs `polkit error: Authorization requires interaction`.
  An XDG autostart entry (`/etc/xdg/autostart/snapd-polkit-agent.desktop`) runs at graphical login. It must not set
  `X-GNOME-Autostart-Phase`: gnome-session 49+ silently skips such entries. OpenRC filters the
  environment of user services, so the entry writes the display variables to `$XDG_RUNTIME_DIR/snapd-polkit-agent.env`,
  then restarts the user service `snapd-polkit-agent`. That service sources the file and runs polkit-gnome (or the
  KDE, MATE or LXQt agent) in the OpenRC user session. The agent isn't in a runlevel; only the autostart entry starts it.

## Limitations

- User daemons work, but snapd still gates them behind `snap set system experimental.user-daemons=true`, upstream as well.
- Socket-activated snap services (`.socket` units are marked active but nothing listens on them).
- Type=notify readiness and the watchdog (notify services are treated as simple).
- App Center's Manage page (installed apps / updates) shows "Something went wrong", because it also queries PackageKit,
  which Artix lacks. Explore, search and install work; use `snap list` / `sudo snap refresh`. Keep snap-store on
  `latest/stable` (held): `2/stable` doesn't pick up host GTK themes.

## Scripts (in the parent directory)

- `../install.sh [version]`: first-time setup. It installs the build dependencies, fetches the newest snapd release (or the given version), applies the patches, builds and installs the package, then enables and starts the OpenRC services (system and, for you, user).
- `../update.sh [version]`: does the same fetch, patch, build and install when a newer upstream release exists, then restarts snapd. `FORCE=1` rebuilds the current version. If a patch no longer applies, it stops before building and leaves the installed version alone. Patches are applied with `--fuzz=0`, so a hunk that drifted fails loudly instead of landing in the wrong place. `DRY_RUN=1` only checks whether the patches still apply.
- `../shellpath.sh add|remove|status`: `install.sh` runs `add`. It puts `/var/lib/snapd/snap/bin` on PATH in non-login shells too (new terminal tabs), which never read `/etc/profile.d/snapd.sh`. It handles bash (`/etc/bash/bashrc.d/snapd.bashrc`, or a block in `/etc/bash.bashrc`), zsh (`/etc/zsh/zshenv`), tcsh/csh (`/etc/csh.cshrc`), nushell (vendor autoload), xonsh (`/etc/xonsh/rc.d`) and elvish (the user's `rc.elv`, because elvish has no system rc). sh, dash, ksh and other POSIX shells use the packaged profile.d script at login, and fish uses the packaged vendor_conf.d file. Run `add` again after installing a new shell. Edits to shared files are marked blocks that `remove` (run by `uninstall.sh`) takes out again.
- `../uninstall.sh [-y] [--purge-home]`: removes every snap through snapd (apps first, then runtimes and bases, then the snapd snap), stops the OpenRC services and removes them from their runlevels (yours and every user's), removes the package, and cleans up what is left (`/var/lib/snapd`, `/var/snap`, `/snap`, compat logs and state, generated units). Users' `~/snap` is only deleted with `--purge-home` or when you answer yes at the prompt.

## GTK and cursor themes in snaps (`snapd-themes`)

Snaps can't see the host's `/usr/share/themes` or `~/.themes`. So any GTK theme that
gtk-common-themes doesn't ship falls back to light Adwaita: white title bars in
dark mode. Every desktop snap does search `/var/lib/snapd/desktop` (it's in
`XDG_DATA_DIRS`, and it's the same directory inside and outside the sandbox).

The `snapd-themes` boot service runs `/usr/lib/snapd/compat/snapd-theme-sync` once and exits; nothing stays in the background.
- It mirrors every GTK theme from `/usr/share/themes`, `/usr/local/share/themes` and each user's
  `~/.themes` and `~/.local/share/themes` into `/var/lib/snapd/desktop/themes`.
- It hard-links files when it can (no extra disk space; in-place edits show up immediately)
  and copies them otherwise.
- It follows symlinked theme dirs only into the owner's home, `/usr/share`, `/usr/local/share` or `/opt`.

- It also mirrors every cursor theme (any icon theme with a `cursors/` dir) from `/usr/share/icons`,
  `/usr/local/share/icons`, `~/.icons` and `~/.local/share/icons` into `/var/lib/snapd/desktop/icons/<name>`
  (only `cursors/` and `index.theme`). Each such dir carries a `.snapd-theme-sync` marker; dirs without it,
  such as snapd's own `hicolor`, are never touched.
- It always exits 0, and it skips the run if `/var/lib/snapd/desktop` is not writable.

The service is in the `default` runlevel with `need localmount`, so it runs only after every filesystem is mounted
read-write. That matters: on the dinit port, a first version without that ordering ran in parallel with the early
read-only remount of `/` for fsck. Its open logfile made the remount fail with EBUSY, and the machine dropped into a
recovery shell. Never move it (or anything else that writes to disk) into the `sysinit` or `boot` runlevel.

Cursors need one more step: libXcursor and libwayland-cursor only search `XCURSOR_PATH`, not `XDG_DATA_DIRS`,
and the desktop extensions' `desktop-launch` resets `XCURSOR_PATH` to the runtime's own (often older) cursors.
`0004-snap-cursor-path.patch` makes snap-exec do two things for strictly confined apps:
- prepend `/var/lib/snapd/desktop/icons` to `XCURSOR_PATH`;
- append `/usr/lib/snapd/snap-cursor-path` as the last command-chain element. `/usr/lib/snapd` is the host's
  inside the sandbox, so this tiny sh helper puts the host mirror back in front after `desktop-launch`, then
  execs the app. It is skipped when the base has no `/bin/sh` (`base: bare`).

A newly added theme shows up after the next boot, or right away with `sudo /usr/lib/snapd/compat/snapd-theme-sync`.
`install.sh` enables the service. `update.sh` only refreshes the mirror once; whether it runs at boot stays as you set it
(`sudo rc-update add|del snapd-themes default`).
GTK4/libadwaita apps ignore GTK themes by design; they follow the dark-mode setting instead.
Snap apps that are already running need a restart to pick up a new cursor.
