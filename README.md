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
docker logs rdesktop-ng | grep password   # the generated login password
```

Or without compose:

```sh
docker build -t docker-rdesktop-ng .
docker run -d --name rdesktop-ng \
  --device /dev/udmabuf \
  --security-opt seccomp=seccomp-userns.json \
  --shm-size 1g \
  -p 3389:3389 \
  -e RDP_PASSWORD=pick-a-password \
  -v "$PWD/config:/config" \
  docker-rdesktop-ng
```

Then connect to `host:3389` with user `rdp-user` and your password. Clients that
work: `xfreerdp3` / `sdl-freerdp3`, Remmina, KRDC, and Windows `mstsc`.
The image uses a self-signed certificate, so accept the warning or use
`/cert:ignore` (FreeRDP).

```sh
xfreerdp3 /v:localhost /u:rdp-user /p:pick-a-password /cert:ignore /gfx /dynamic-resolution +clipboard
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

## VS Code, Chrome and other Chromium/Electron apps

VS Code, Chrome, Chromium, Slack, Discord, Obsidian and other apps built on
Chromium or Electron sandbox themselves with unprivileged **user
namespaces**. Docker's default seccomp profile blocks those, so the apps
crash on startup with a sandbox error, often leaving a `core.*` file in
the directory you launched them from.

`seccomp-userns.json` is Docker's default profile with one change: it
allows `clone`, `clone3`, `unshare` and `setns`, the calls needed to create
namespaces. `docker-compose.yml` uses it automatically; with `docker run`,
pass `--security-opt seccomp=seccomp-userns.json`. The apps then run with
their sandbox working, with no `--no-sandbox` needed.

To install VS Code, add `code` (Arch's open-source build) to
`pacman-packages.txt`, or `visual-studio-code-bin` (Microsoft's build, with
the Marketplace) to `aur-packages.txt`. Both were tested.

If user namespaces are still blocked, the container prints a warning at
startup. On Ubuntu 23.10+ hosts, AppArmor also restricts them; the warning
gives the `sysctl` that fixes it. As a last resort, start the app with
`--no-sandbox`.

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
the seccomp profile (`SECCOMP_PROFILE`), `SHM_SIZE`, `CONFIG_DIR`, the container name, hostname, image tag, and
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
| `RDP_PASSWORD` | *(generated)* | Login and sudo password. There is no fixed default: if unset, a random one is generated on first start, printed in `docker logs`, and saved in `/config/.config/rdesktop-ng/generated-password` so it survives recreating the container. |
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

The image installs three package lists:

- **`core-packages.txt`**: what the desktop and RDP need. Leave it alone
  unless you know what you're removing.
- **`pacman-packages.txt`**: your apps from the official repos. If it
  doesn't exist, the build uses `pacman-packages.txt.example` (Firefox,
  Dolphin, Kate, Okular and a few more).
- **`aur-packages.txt`**: your [AUR](https://aur.archlinux.org) packages.
  If it doesn't exist, the build uses `aur-packages.txt.example`, which
  installs nothing.

Your two lists are git-ignored, so they stay yours.

```sh
cp pacman-packages.txt.example pacman-packages.txt
cp aur-packages.txt.example aur-packages.txt
$EDITOR pacman-packages.txt aur-packages.txt
./validate-packages.sh        # catches mistakes in seconds
docker compose build
```

Put one or more names per line; `#` starts a comment. `pacman-packages.txt`
takes anything `pacman -S` accepts from the official repos: package names,
groups (`kde-utilities`), virtual packages (`ttf-font`), and `repo/name`.
`aur-packages.txt` takes AUR package names; their AUR dependencies are
pulled in automatically.

### AUR packages

AUR packages are built in a separate `aur-builder` stage of the Dockerfile:

- `yay` builds them as an unprivileged user, with tests skipped
  (`--nocheck`). Build-only dependencies are removed afterwards.
- Only the finished packages, the ones you listed plus their runtime AUR
  dependencies, are copied into the image and installed with `pacman -U`.
  Compilers, `base-devel` and `yay` never reach the image.
- With an empty list the stage does nothing and never contacts the AUR.

**The AUR is user-submitted and unvetted.** A PKGBUILD runs arbitrary code
during your build. Read it on aur.archlinux.org before adding a package; the
validator prints a link for each one. Prefer `-bin` packages where they
exist: they install prebuilt binaries in seconds instead of compiling.

### validate-packages.sh

This catches a bad list before `docker build` does. It runs on any machine
with bash (Linux, macOS, WSL, Git Bash), and checks both lists.

1. **Lint**, with no dependencies: bad names (uppercase, shell characters,
   pacman options), duplicates, overlap with core, and the same package in
   both lists, with line numbers.
2. **Resolve**, with Docker: it starts a throwaway container from the
   Dockerfile's base image. Nothing is downloaded or installed.
   - **Repo packages:** pacman resolves core and your list in one
     transaction, using the build's flags. Missing packages, unmet
     dependencies, and conflicts fail. pacman's downloader is set to
     `/bin/false`, and pacman finishes all its checks before downloading.
   - **AUR packages:** every dependency is followed through the official
     repos and the AUR, including "provides" alternatives, recursively. It
     then checks that the AUR packages' runtime dependencies install cleanly
     alongside everything else, and that no AUR package conflicts with
     anything in the image. For each package it shows the version, the
     votes, how recently it was updated, a review link, and whether it's
     orphaned or flagged out of date.
   - **Wrong list:** an AUR name in `pacman-packages.txt` gets told to move,
     and so does a repo name in `aur-packages.txt`.
3. Without Docker, it only checks names, against archlinux.org and the AUR
   API.

Options are `--lint-only`, `--no-docker`, `--pacman FILE` and `--aur FILE`.
It exits 0 if the lists are valid, 1 if they aren't, and 2 if the check
couldn't run.

It can't promise that an AUR package compiles: an upstream download can
vanish, or the code can fail to build. Only the build shows that, but the
build fails in the AUR stage, before anything else is rebuilt. The repos and
the AUR change daily, so run the validator again right before you build.

Each list is installed in its own layer, so editing one doesn't reinstall
Plasma.

### Trying packages inside the desktop

You can install packages in the running desktop to try them out, then make
the ones you keep permanent:

```sh
sudo pacman -Syu htop          # official repos
yay -S some-aur-package        # AUR (needs INCLUDE_YAY=true, see below)
rdesktop-ng-new-packages       # what you've added since the image was built
```

`rdesktop-ng-new-packages` prints the packages you've explicitly installed
since the image was built, split by list and ready to paste:

```
# add to pacman-packages.txt
htop

# add to aur-packages.txt
some-aur-package
```

Paste them into your lists on the host, run `./validate-packages.sh`, then
`docker compose build`. Anything installed at runtime is gone when the
container is recreated, so don't skip this step for packages you want to keep.

Use `-Syu` (a full upgrade) rather than `-S` at runtime. The image's package
databases are from build time, and installing against stale databases can
fail or leave a partial upgrade.

#### yay (INCLUDE_YAY)

The image has no AUR helper by default. Set `INCLUDE_YAY=true` in `.env`
and rebuild to include `yay` with `base-devel` and `git`, which adds about
550 MB:

```sh
echo INCLUDE_YAY=true >> .env
docker compose build && docker compose up -d
```

`yay` asks for your password (`RDP_PASSWORD`) when it needs sudo. `yay`
is built in its own stage, so switching it on or off doesn't rebuild your AUR
packages.

## What works

Tested with FreeRDP 3 against Plasma 6.8.4:

- Login with the right password; the wrong password is refused.
- Keyboard and mouse.
- Dynamic resolution: the desktop resizes to the client window.
- Text clipboard both ways. Text has to be copied while connected; whatever
  was on the client clipboard before connecting isn't sent.
- Reconnecting: the desktop and open apps stay as you left them.
- X11 apps through Xwayland.
- VS Code (both `code` and `visual-studio-code-bin`) with its sandbox
  working, using `seccomp-userns.json`.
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
aur-packages.txt.example                      AUR packages (none by default); copy to aur-packages.txt
validate-packages.sh                          check the package lists before building
root/usr/local/bin/rdesktop-ng-new-packages   list packages installed since build, for the lists
docker-compose.yml, .env.example              every setting as a variable
docker-compose.override.yml.example           extra volumes/devices, merged by Compose
seccomp-userns.json                           Docker's seccomp profile + user namespaces (Electron/Chromium apps; Apache-2.0)
LICENSE, THIRD_PARTY_NOTICES.md, LICENSES/    MIT for this project; Apache-2.0 notice for the seccomp profile
root/
  usr/local/bin/entrypoint.sh                 root: user, devices, cert, dbus, drop privileges
  usr/local/libexec/rdesktop-ng/session.sh    user: Plasma config, PipeWire, startplasma-wayland
  usr/local/libexec/rdesktop-ng/bin/kwin_wayland   shim: adds --virtual/--width/--height
  usr/local/libexec/rdesktop-ng/krdp.sh       keeps krdpserver running
  etc/xdg/autostart/rdesktop-ng-krdp.desktop  starts krdp.sh with the session
```

## License

MIT; see [`LICENSE`](LICENSE). The exception is `seccomp-userns.json`, a
modified copy of Docker's default seccomp profile, which stays under the
Apache License 2.0; see [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
