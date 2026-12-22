# syntax=docker/dockerfile:1
#
# docker-rdesktop-ng: a KDE Plasma desktop you can RDP into.
#
# Plasma 6.8+ is Wayland-only, so instead of xrdp + an X11 session (what the
# original rdesktop image did) this runs KWin's headless "virtual" Wayland
# backend and serves it with KRdp, KDE's own RDP server.
#
# Packages come from two lists (same format, parsed by the same awk program
# as validate-packages.sh):
#   core-packages.txt     what the image needs; committed
#   pacman-packages.txt   your extras; git-ignored, falls back to
#                         pacman-packages.txt.example when absent
FROM archlinux:latest

# 1) Core. Arch tracks upstream KDE closely, so this pulls the latest Plasma.
COPY core-packages.txt /tmp/pkgs/
RUN pkgs="$(awk '{gsub(/\r/,""); sub(/#.*/,""); for(i=1;i<=NF;i++) print $i}' /tmp/pkgs/core-packages.txt)" \
 && pacman -Syu --noconfirm --needed $pkgs \
 && pacman -Scc --noconfirm \
 && rm -rf /var/cache/pacman/pkg/*

# 2) Your packages. Its own layer, so editing the list doesn't reinstall core.
#    The [t] glob makes pacman-packages.txt optional.
COPY pacman-packages.txt.example pacman-packages.tx[t] /tmp/pkgs/
RUN list=/tmp/pkgs/pacman-packages.txt; \
    if [ ! -f "$list" ]; then \
        echo "pacman-packages.txt not found, using pacman-packages.txt.example"; \
        list="$list.example"; \
    fi; \
    pkgs="$(awk '{gsub(/\r/,""); sub(/#.*/,""); for(i=1;i<=NF;i++) print $i}' "$list")"; \
    if [ -n "$pkgs" ]; then \
        echo "Installing from $(basename "$list"):" $pkgs; \
        # -Syu, not -S: the core layer may be cached from an older repo state.
        pacman -Syu --noconfirm --needed $pkgs || { \
            echo; echo "Package install failed. Run ./validate-packages.sh to see why."; exit 1; }; \
    fi \
 && pacman -Scc --noconfirm \
 && rm -rf /var/cache/pacman/pkg/* /tmp/pkgs

# 3) Fixups. After all installs, since layer 2 may have upgraded these.
#    kwin_wayland ships with the cap_sys_nice file capability. Docker's default
#    capability set doesn't include it, so exec() fails with EPERM. KWin only
#    uses it for realtime scheduling, which a headless session doesn't need.
RUN setcap -r /usr/bin/kwin_wayland \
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
