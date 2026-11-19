# snapd-openrc

snapd ported to run without systemd, for Artix Linux with OpenRC (0.60 or newer: needs user services).
The dinit version lives in a separate repo (snapdinit).

    ./install.sh            first-time setup (builds and installs the package, enables the services)
    ./update.sh [version]   rebuild against a newer snapd release (FORCE=1, DRY_RUN=1)
    ./uninstall.sh [-y]     remove all snaps, the services and the package
    ./shellpath.sh add      put snap apps on PATH in every installed shell

Other users on the same machine enable their per-user services once:

    rc-update -U add snapd.session-agent default
    rc-update -U add snapd-user-services default

How it works, the patches, the OpenRC services, theme/cursor handling and known
limitations: see [pkg/README.md](pkg/README.md).
*made with ai btw (claude)*
