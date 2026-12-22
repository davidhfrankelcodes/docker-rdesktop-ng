# docker-rdesktop-ng

A full **KDE Plasma** desktop in a container that you connect to with any RDP
client. It replaces the discontinued
[linuxserver/docker-rdesktop](https://github.com/linuxserver/docker-rdesktop),
rebuilt for **Plasma 6.8+**, which is Wayland-only.

## Why the old approach stopped working

rdesktop ran `xrdp`, which starts an **X11** session (Xorg/xorgxrdp) per
login. Plasma 6.8 removed the X11 session, so there is no KDE session for
xrdp to start.

This image never needs X11:

| Piece | Old rdesktop | rdesktop-ng |
|---|---|---|
| Display server | Xorg + xorgxrdp | `kwin_wayland --virtual` (headless Wayland) |
| RDP server | xrdp | **KRdp**, KDE's own RDP server |
| Screen capture | X11 framebuffer | KWin screencast → PipeWire → H.264 |
| Input | X11 | KWin fake-input protocol |
| X11 apps | native | Xwayland (`DISPLAY=:0`), started by KWin |

The session starts the way it does on a real machine
(`startplasma-wayland` → `plasma_session` → `kwin_wayland_wrapper`). A shim
in `PATH` adds `--virtual` to KWin so it renders to memory instead of a
monitor.

## Quick start

```sh
docker compose up -d --build   # uses pacman-packages.txt(.example)
```

Or without compose:

```sh
docker build -t docker-rdesktop-ng .
docker run -d --name rdesktop-ng \
  --device /dev/udmabuf \
  --shm-size 1g \
  -p 3389:3389 \
  -e RDP_PASSWORD=changeme \
  -v "$PWD/config:/config" \
  docker-rdesktop-ng
```

Then connect to `host:3389` with user `rdp-user` and your password. Clients that
work: `xfreerdp3` / `sdl-freerdp3`, Remmina, KRDC, and Windows `mstsc`.
The image uses a self-signed certificate, so accept the warning or use
`/cert:ignore` (FreeRDP).

```sh
xfreerdp3 /v:localhost /u:rdp-user /p:changeme /cert:ignore /gfx /dynamic-resolution +clipboard
```

## A render device is required

KWin 6.8 cannot composite without a render device. Pass in one of these:

- **`--device /dev/udmabuf`**: software rendering with Mesa llvmpipe. Needs
  no GPU. KWin only enables its software fallback when `/dev/udmabuf` exists.
  Most distro kernels build it in (`CONFIG_UDMABUF=y`); if it is missing, run
  `sudo modprobe udmabuf`.
- **`--device /dev/dri`**: GPU acceleration (Intel/AMD with Mesa drivers).

If neither device is present, the container stops at startup with an error
saying so. The entrypoint adds the desktop user to whatever groups own these
device nodes, so you don't need `--group-add`.

## Configuration

Everything in `docker-compose.yml` is a variable with a default. To change
settings, copy `.env.example` to `.env` and edit it; Compose reads it
automatically:

```sh
cp .env.example .env   # set RDP_PASSWORD at least
docker compose up -d
```

Besides the container variables below, `.env` sets the published port and
bind address (`RDP_PORT`, `RDP_BIND`), the render device (`RENDER_DEVICE`),
`SHM_SIZE`, `CONFIG_DIR`, the container name, hostname, image tag, and
restart policy.

For anything `.env` can't express, such as extra volume mounts, more
devices or more environment variables, use a Compose override file. Compose
loads `docker-compose.override.yml` automatically and merges it on top of
`docker-compose.yml`, and the file is git-ignored:

```sh
cp docker-compose.override.yml.example docker-compose.override.yml
$EDITOR docker-compose.override.yml   # e.g. - ~/Documents:/config/Documents
docker compose config                 # check the merged result
docker compose up -d
```

List entries (volumes, ports, devices) are added to the base file's.
Single values replace them. A volume with the same container path as a base
one replaces it. Running with an explicit `-f docker-compose.yml` skips the
override.

| Variable | Default | Meaning |
|---|---|---|
| `RDP_USER` | `rdp-user` | Login name. Also the Linux user, in `wheel` for `sudo`. |
| `RDP_PASSWORD` | *(generated)* | Login and sudo password. If unset on first start, a random one is printed in `docker logs`. |
| `RDP_PASSWORD_FILE` | | Read the password from a file (Docker secrets). |
| `PUID` / `PGID` | `1000` | UID/GID of the user, so files in `/config` belong to you on the host. |
| `RESOLUTION` | `1920x1080` | Starting size of the virtual screen. Clients that send their size (`/dynamic-resolution` in FreeRDP, "resize" in Remmina/mstsc) resize it. |
| `RDP_QUALITY` | KRdp default | Upper bound of the H.264 quality, 0–100. |
| `TZ` | `Etc/UTC` | Timezone. |

`/config` is the user's home directory. Plasma settings, the TLS certificate
(`/config/.config/rdesktop-ng/ssl/`) and your files persist there. To use
your own certificate, replace `cert.pem` and `key.pem`.

Logins are checked with PAM against the Linux account, so `passwd` inside
the desktop also changes the RDP password. Setting `RDP_PASSWORD` resets the
password on every start.

## Choosing packages

The image installs two package lists:

- **`core-packages.txt`**: what the desktop and RDP need. Leave it alone
  unless you know what you're removing.
- **`pacman-packages.txt`**: your apps. This file is git-ignored, so your
  list stays yours. If it doesn't exist, the build uses
  `pacman-packages.txt.example` (Firefox, Dolphin, Kate, Okular and a few
  more).

```sh
cp pacman-packages.txt.example pacman-packages.txt
$EDITOR pacman-packages.txt
./validate-packages.sh        # catches mistakes in seconds
docker compose build
```

Put one or more names per line; `#` starts a comment. Anything `pacman -S`
accepts from the official repos works: package names, groups
(`kde-utilities`), virtual packages (`ttf-font`), and `repo/name`. AUR
packages are not available.

### validate-packages.sh

This catches a bad list before `docker build` does. It runs on any machine
with bash (Linux, macOS, WSL, Git Bash).

1. **Lint**, with no dependencies: bad names (uppercase, shell characters,
   pacman options), duplicates, and overlap with core, with line numbers.
2. **Resolve**, with Docker: it starts a throwaway container from the
   Dockerfile's base image and has pacman resolve core and your list in one
   transaction, using the build's flags. Packages that don't exist (with the
   AUR named as the likely reason), unmet dependencies, and conflicts, both
   within your list and against core, all fail here. Nothing is downloaded:
   pacman's downloader is set to `/bin/false`, and pacman finishes all its
   checks before it downloads. It takes about 5 seconds.
3. Without Docker, it falls back to the archlinux.org API. That confirms
   names and groups exist but can't check dependencies or conflicts.

Options are `--lint-only` and `--no-docker`, and you can pass a file to
check one that isn't `pacman-packages.txt`. It exits 0 if the list is
valid, 1 if it isn't, and 2 if the check couldn't run.

The check is against today's repos. Arch changes daily, so run it again
right before you build.

Your packages are installed in their own layer, so editing the list doesn't
reinstall Plasma.

### Installing at runtime

You can also run `sudo pacman -S <pkg>` inside the desktop. Those packages
are gone when the container is recreated, so put anything you want to keep
in `pacman-packages.txt`.

## What works

Tested with FreeRDP 3 against Plasma 6.8.4:

- Login with the right password; the wrong password is refused.
- Keyboard and mouse.
- Dynamic resolution: the desktop resizes to the client window.
- Text clipboard both ways. Text has to be copied while connected; whatever
  was on the client clipboard before connecting isn't sent.
- Reconnecting: the desktop and open apps stay as you left them.
- X11 apps through Xwayland.
- Software rendering (`/dev/udmabuf`) and a GPU (`/dev/dri`).

## Limitations

- **One session.** Every RDP client sees and controls the same desktop.
  rdesktop worked the same way; xrdp gave each login its own session.
- **No audio redirection.** KRdp doesn't support it.
- **No login lockout.** Failed logins are not rate-limited. Don't expose port
  3389 to the internet: use a VPN, an SSH tunnel, or a firewall allowlist.
- No screen locker (`--no-lockscreen`). The RDP login is the lock.
- No systemd in the container. Plasma uses its classic non-systemd startup.
  Warnings in the log about `org.freedesktop.systemd1`, RTKit, polkit, and
  `/dev/fuse` are expected and harmless.

## Layout

```
Dockerfile
core-packages.txt                             packages the image needs
pacman-packages.txt.example                   default extras; copy to pacman-packages.txt
validate-packages.sh                          check a package list before building
docker-compose.yml, .env.example              every setting as a variable
docker-compose.override.yml.example           extra volumes/devices, merged by Compose
root/
  usr/local/bin/entrypoint.sh                 root: user, devices, cert, dbus, drop privileges
  usr/local/libexec/rdesktop-ng/session.sh    user: Plasma config, PipeWire, startplasma-wayland
  usr/local/libexec/rdesktop-ng/bin/kwin_wayland   shim: adds --virtual/--width/--height
  usr/local/libexec/rdesktop-ng/krdp.sh       keeps krdpserver running
  etc/xdg/autostart/rdesktop-ng-krdp.desktop  starts krdp.sh with the session
```
