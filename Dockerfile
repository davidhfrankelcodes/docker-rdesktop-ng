# syntax=docker/dockerfile:1
#
# docker-rdesktop-ng: a KDE Plasma desktop you can RDP into.
#
# Plasma 6.8+ is Wayland-only, so instead of xrdp + an X11 session (what the
# original rdesktop image did) this runs KWin's headless "virtual" Wayland
# backend and serves it with KRdp, KDE's own RDP server.
FROM archlinux:latest

# Arch tracks upstream KDE closely, so a rebuild always pulls the latest Plasma.
RUN pacman -Syu --noconfirm --needed \
      catatonit \
      plasma-desktop plasma-workspace kwin krdp kscreen \
      xorg-xwayland xdg-desktop-portal xdg-desktop-portal-kde xdg-desktop-portal-gtk \
      pipewire pipewire-pulse wireplumber \
      breeze breeze-gtk kde-gtk-config plasma-pa plasma-systemmonitor \
      systemsettings kinfocenter kmenuedit \
      konsole dolphin kate ark spectacle gwenview okular firefox \
      noto-fonts noto-fonts-emoji noto-fonts-cjk ttf-hack \
      dbus sudo openssl libcap mesa vulkan-swrast \
      which nano less git curl \
 && pacman -Scc --noconfirm \
 && rm -rf /var/cache/pacman/pkg/* \
 # kwin_wayland ships with the cap_sys_nice file capability. Docker's default
 # capability set doesn't include it, so exec() fails with EPERM. KWin only
 # uses it for realtime scheduling, which a headless session doesn't need.
 && setcap -r /usr/bin/kwin_wayland \
 && sed -i 's/^#\s*\(en_US.UTF-8\)/\1/' /etc/locale.gen && locale-gen \
 && echo '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/wheel

COPY root/ /

ENV LANG=en_US.UTF-8 \
    PUID=1000 \
    PGID=1000 \
    RDP_USER=rdp-user \
    RESOLUTION=1920x1080 \
    TZ=Etc/UTC

EXPOSE 3389/tcp
VOLUME ["/config"]
STOPSIGNAL SIGTERM
ENTRYPOINT ["/usr/bin/catatonit", "--", "/usr/local/bin/entrypoint.sh"]
