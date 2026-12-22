# syntax=docker/dockerfile:1
#
# docker-rdesktop-ng: a KDE Plasma desktop you can RDP into.
#
# Plasma 6.8+ is Wayland-only, so instead of xrdp + an X11 session (what the
# original rdesktop image did) this runs KWin's headless "virtual" Wayland
# backend and serves it with KRdp, KDE's own RDP server.
#
# Packages come from three lists (same format, parsed by the same awk program
# as validate-packages.sh):
#   core-packages.txt     what the image needs; committed
#   pacman-packages.txt   your official-repo extras; git-ignored, falls back
#                         to pacman-packages.txt.example
#   aur-packages.txt      your AUR packages; git-ignored, falls back to
#                         aur-packages.txt.example (empty)

# ---- AUR builder ------------------------------------------------------------
# Builds AUR packages as an unprivileged user with yay, then keeps only the
# finished packages the final image needs. Compilers and build deps stay in
# this stage. With an empty list it does nothing and never contacts the AUR.
FROM archlinux:latest AS aur-builder
COPY aur-packages.txt.example aur-packages.tx[t] /tmp/aur/
RUN set -eu; \
    mkdir -p /aur-out; \
    list=/tmp/aur/aur-packages.txt; \
    [ -f "$list" ] || list="$list.example"; \
    pkgs="$(awk '{gsub(/\r/,""); sub(/#.*/,""); for(i=1;i<=NF;i++) print $i}' "$list")"; \
    if [ -z "$pkgs" ]; then echo "No AUR packages in $(basename "$list")."; exit 0; fi; \
    echo "Building AUR packages from $(basename "$list"):" $pkgs; \
    pacman -Syu --noconfirm --needed base-devel git sudo; \
    # No debug packages, parallel make, fast package compression.
    sed -i -e '/^OPTIONS=/s/\([( ]\)debug\([ )]\)/\1!debug\2/' \
           -e "s/^#\?MAKEFLAGS=.*/MAKEFLAGS=\"-j$(nproc)\"/" \
           -e 's/^COMPRESSZST=.*/COMPRESSZST=(zstd -c -T0 -3 -)/' /etc/makepkg.conf; \
    useradd -m builder; \
    echo 'builder ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/builder; \
    su builder -c 'cd ~ && git clone --depth 1 https://aur.archlinux.org/yay-bin.git && cd yay-bin && makepkg -si --noconfirm'; \
    before="$(pacman -Qqm)"; \
    # --removemake drops build-only deps afterwards, so what's left are the
    # listed packages and their runtime AUR deps. --nocheck skips test suites,
    # which often fail in containers.
    su builder -c "yay -S --noconfirm --needed --removemake --mflags --nocheck --answerdiff None --answerclean None $(echo $pkgs)" \
        || { echo; echo "AUR build failed. ./validate-packages.sh catches most causes; a compile error is the PKGBUILD's."; exit 1; }; \
    for p in $(pacman -Qqm); do \
        if echo "$before" | grep -qx "$p"; then case " $(echo $pkgs) " in *" $p "*) ;; *) continue ;; esac; fi; \
        ver="$(pacman -Q "$p" | cut -d' ' -f2)"; \
        f="$(find /home/builder/.cache/yay /home/builder/yay-bin -name "$p-$ver-*.pkg.tar.*" ! -name '*.sig' | head -n1)"; \
        [ -n "$f" ] || { echo "Built package file for $p $ver not found"; exit 1; }; \
        cp "$f" /aur-out/; \
    done; \
    echo "AUR packages for the image:"; ls -1 /aur-out

# ---- yay builder (INCLUDE_YAY) ----------------------------------------------
# Builds the yay AUR helper for use *inside* the running desktop, for trying
# packages before adding them to the lists. Separate from aur-builder so
# toggling it doesn't rebuild your AUR packages. Off by default.
FROM archlinux:latest AS yay-builder
ARG INCLUDE_YAY=false
RUN set -eu; \
    mkdir -p /yay-out; \
    case "$INCLUDE_YAY" in true|1|yes) ;; *) echo "INCLUDE_YAY=$INCLUDE_YAY: not including yay."; exit 0 ;; esac; \
    pacman -Syu --noconfirm --needed base-devel git; \
    useradd -m builder; \
    su builder -c 'cd ~ && git clone --depth 1 https://aur.archlinux.org/yay-bin.git && cd yay-bin && makepkg --noconfirm'; \
    find /home/builder/yay-bin -name 'yay-bin-*.pkg.tar.*' ! -name '*-debug-*' ! -name '*.sig' -exec cp {} /yay-out/ \; ; \
    ls -1 /yay-out

# ---- image ----------------------------------------------------------------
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

# 3) AUR packages, built in the aur-builder stage. pacman -U pulls their
#    repo dependencies from the sync databases refreshed in layer 2.
COPY --from=aur-builder /aur-out/ /tmp/aur-out/
RUN if ls /tmp/aur-out/*.pkg.tar.* >/dev/null 2>&1; then \
        pacman -U --noconfirm --needed /tmp/aur-out/*.pkg.tar.*; \
    fi \
 && pacman -Scc --noconfirm \
 && rm -rf /var/cache/pacman/pkg/* /tmp/aur-out

# 4) yay + base-devel, only when built with INCLUDE_YAY=true. The makepkg.conf
#    tweaks match aur-builder: no debug packages, parallel make.
COPY --from=yay-builder /yay-out/ /tmp/yay-out/
RUN if ls /tmp/yay-out/*.pkg.tar.* >/dev/null 2>&1; then \
        pacman -Syu --noconfirm --needed base-devel git \
     && pacman -U --noconfirm --needed /tmp/yay-out/*.pkg.tar.* \
     && sed -i -e '/^OPTIONS=/s/\([( ]\)debug\([ )]\)/\1!debug\2/' \
               -e 's/^#\?MAKEFLAGS=.*/MAKEFLAGS="-j$(nproc)"/' /etc/makepkg.conf; \
    fi \
 && pacman -Scc --noconfirm \
 && rm -rf /var/cache/pacman/pkg/* /tmp/yay-out

# 5) Fixups. After all installs, since layers 2-4 may have upgraded these.
#    kwin_wayland ships with the cap_sys_nice file capability. Docker's default
#    capability set doesn't include it, so exec() fails with EPERM. KWin only
#    uses it for realtime scheduling, which a headless session doesn't need.
RUN setcap -r /usr/bin/kwin_wayland \
 && sed -i 's/^#\s*\(en_US.UTF-8\)/\1/' /etc/locale.gen && locale-gen \
 && echo '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/wheel \
 # Record what the image shipped with, for rdesktop-ng-new-packages.
 && mkdir -p /usr/share/rdesktop-ng \
 && pacman -Qqe | sort > /usr/share/rdesktop-ng/build-packages.txt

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
