#!/bin/bash
# Root-side container setup, then drop to the desktop user.
set -euo pipefail

log() { echo "[rdesktop-ng] $*"; }

RDP_USER="${RDP_USER:-rdp-user}"
PUID="${PUID:-1000}"
PGID="${PGID:-1000}"
HOME_DIR=/config

# ---- user -----------------------------------------------------------------
new_user=0
if ! getent group "$PGID" >/dev/null; then
    groupadd -g "$PGID" "$RDP_USER"
fi
if ! id "$RDP_USER" >/dev/null 2>&1; then
    # Free the UID if some image user already owns it.
    if other="$(getent passwd "$PUID" | cut -d: -f1)" && [[ -n "$other" ]]; then
        userdel "$other"
    fi
    useradd -u "$PUID" -g "$PGID" -G wheel -d "$HOME_DIR" -M -s /bin/bash "$RDP_USER"
    new_user=1
fi

# ---- password -------------------------------------------------------------
# This is both the RDP login and the sudo password.
if [[ -n "${RDP_PASSWORD_FILE:-}" ]]; then
    RDP_PASSWORD="$(<"$RDP_PASSWORD_FILE")"
fi
# With no password configured, generate one on first start and keep it in
# /config, so recreating the container doesn't silently change it. There is
# deliberately no fixed default password.
GENERATED_PW="$HOME_DIR/.config/rdesktop-ng/generated-password"
if [[ -n "${RDP_PASSWORD:-}" ]]; then
    echo "$RDP_USER:$RDP_PASSWORD" | chpasswd
elif [[ -s "$GENERATED_PW" ]]; then
    # Only on a fresh user: on a plain restart keep whatever is set now,
    # e.g. after `passwd` inside the desktop.
    if [[ "$new_user" == 1 ]]; then
        echo "$RDP_USER:$(<"$GENERATED_PW")" | chpasswd
    fi
    log "No RDP_PASSWORD set; using the generated password saved in $GENERATED_PW"
else
    RDP_PASSWORD="$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-20)"
    mkdir -p "$(dirname "$GENERATED_PW")"
    (umask 077; printf '%s\n' "$RDP_PASSWORD" > "$GENERATED_PW")
    echo "$RDP_USER:$RDP_PASSWORD" | chpasswd
    log "No RDP_PASSWORD set. Generated password for '$RDP_USER': $RDP_PASSWORD"
    log "  (saved in $GENERATED_PW; set RDP_PASSWORD to choose your own)"
fi
mkdir -p "$HOME_DIR"
chown "$PUID:$PGID" "$HOME_DIR"

# ---- GPU / udmabuf --------------------------------------------------------
# KWin needs a render device. With a GPU passed in (/dev/dri) it uses that;
# otherwise it falls back to llvmpipe, which in KWin 6.8 *requires* /dev/udmabuf.
have_render=0
for dev in /dev/dri/renderD* /dev/udmabuf; do
    [[ -c "$dev" ]] || continue
    have_render=1
    gid="$(stat -c %g "$dev")"
    grp="$(getent group "$gid" | cut -d: -f1 || true)"
    if [[ -z "$grp" ]]; then
        grp="hostdev$gid"
        groupadd -g "$gid" "$grp"
    fi
    usermod -aG "$grp" "$RDP_USER"
done
if [[ "$have_render" == 0 ]]; then
    log "ERROR: no render device. KWin cannot start without one."
    log "Run with '--device /dev/dri' (GPU) or '--device /dev/udmabuf' (software rendering)."
    exit 1
fi

# ---- user namespaces (Chromium/Electron sandbox) ---------------------------
# VS Code, Chrome, Slack, etc. sandbox themselves with unprivileged user
# namespaces. Docker's default seccomp profile blocks them, so those apps
# crash on startup (often leaving a core.* file behind).
if ! setpriv --reuid="$PUID" --regid="$PGID" --clear-groups \
        unshare --user --map-root-user --net --pid --fork true 2>/dev/null; then
    log "WARNING: user namespaces are blocked in this container."
    log "  Chromium/Electron apps (VS Code, Chrome, Slack...) will crash on start."
    log "  Fix: run with '--security-opt seccomp=seccomp-userns.json' (docker-compose.yml does)."
    if [[ -r /proc/sys/kernel/apparmor_restrict_unprivileged_userns ]] \
       && [[ "$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns)" == 1 ]]; then
        log "  This host's AppArmor also restricts them (Ubuntu 23.10+). On the host:"
        log "    sudo sysctl kernel.apparmor_restrict_unprivileged_userns=0"
    fi
    log "  Or start those apps with --no-sandbox (less safe)."
fi

# ---- TLS certificate for RDP ---------------------------------------------
SSL_DIR="$HOME_DIR/.config/rdesktop-ng/ssl"
mkdir -p "$SSL_DIR"
if [[ ! -s "$SSL_DIR/cert.pem" || ! -s "$SSL_DIR/key.pem" ]]; then
    log "Generating self-signed TLS certificate"
    openssl req -x509 -newkey rsa:3072 -nodes -days 3650 \
        -subj "/CN=${HOSTNAME:-rdesktop-ng}" \
        -keyout "$SSL_DIR/key.pem" -out "$SSL_DIR/cert.pem" 2>/dev/null
fi
chmod 600 "$SSL_DIR/key.pem"
chown -R "$PUID:$PGID" "$HOME_DIR/.config"

# ---- timezone ------------------------------------------------------------
if [[ -f "/usr/share/zoneinfo/$TZ" ]]; then
    ln -sf "/usr/share/zoneinfo/$TZ" /etc/localtime
fi

# ---- system bus -----------------------------------------------------------
# Plasma talks to the system bus (locale1, upower, polkit...). Having a bus,
# even with nothing on it, avoids long D-Bus timeouts during startup.
mkdir -p /run/dbus
rm -f /run/dbus/pid
dbus-daemon --system --fork

# ---- runtime dir ----------------------------------------------------------
RUNTIME_DIR="/run/user/$PUID"
rm -rf "$RUNTIME_DIR"
mkdir -p "$RUNTIME_DIR"
chown "$PUID:$PGID" "$RUNTIME_DIR"
chmod 700 "$RUNTIME_DIR"

# KRdp authenticates RDP logins against this account via PAM, so the
# password never has to be handed to the session.
unset RDP_PASSWORD

log "Starting Plasma for $RDP_USER ($PUID:$PGID) at ${RESOLUTION:-1920x1080}"
cd "$HOME_DIR"
exec setpriv --reuid="$PUID" --regid="$PGID" --init-groups \
    env -i \
        HOME="$HOME_DIR" USER="$RDP_USER" LOGNAME="$RDP_USER" SHELL=/bin/bash \
        PATH="/usr/local/libexec/rdesktop-ng/bin:/usr/local/bin:/usr/bin:$HOME_DIR/.local/bin" \
        LANG="${LANG:-en_US.UTF-8}" TZ="${TZ:-Etc/UTC}" \
        XDG_RUNTIME_DIR="$RUNTIME_DIR" \
        RESOLUTION="${RESOLUTION:-1920x1080}" \
        RDP_QUALITY="${RDP_QUALITY:-}" \
        /usr/local/libexec/rdesktop-ng/session.sh
