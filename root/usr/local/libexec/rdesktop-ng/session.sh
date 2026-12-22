#!/bin/bash
# Runs as the desktop user: session bus, PipeWire, then the normal Plasma
# Wayland startup (startplasma-wayland -> plasma_session -> kwin_wayland_wrapper).
set -euo pipefail

export XDG_SESSION_TYPE=wayland
export XDG_CURRENT_DESKTOP=KDE
export XDG_SESSION_DESKTOP=KDE
export XDG_CONFIG_HOME="$HOME/.config"
# Qt logs to journald when it sees a journal socket; there is none here.
export QT_FORCE_STDERR_LOGGING=1
# KWin grants privileged Wayland protocols (screencast, fake input) only to
# processes it can match to a .desktop file. KRdp is started by us, so skip it.
export KWIN_WAYLAND_NO_PERMISSION_CHECKS=1

mkdir -p "$XDG_CONFIG_HOME"

# No systemd in the container: use Plasma's classic (non-systemd) boot.
kwriteconfig6 --file startkderc --group General --key systemdBoot false
# Nothing to lock in a remote session; RDP login is the lock.
kwriteconfig6 --file kscreenlockerrc --group Daemon --key Autolock false
kwriteconfig6 --file kscreenlockerrc --group Daemon --key LockOnResume false
# No hardware to power-manage.
kwriteconfig6 --file powerdevilrc --group AC --group Display --key TurnOffDisplayWhenIdle false
kwriteconfig6 --file powerdevilrc --group AC --group SuspendAndShutdown --key AutoSuspendAction 0
# File indexing burns CPU for little gain in a container.
kwriteconfig6 --file baloofilerc --group "Basic Settings" --key Indexing-Enabled false
# Session restore would reopen apps on a server that never "logs out".
kwriteconfig6 --file ksmserverrc --group General --key loginMode emptySession

exec dbus-run-session -- bash -c '
    pipewire &
    sleep 0.5
    wireplumber &
    pipewire-pulse &
    exec startplasma-wayland
'
