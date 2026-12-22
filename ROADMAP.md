# Roadmap

## Audio redirection

**Status:** researched, not started. Researched on 2026-12-21 against
KRdp 6.8.4.

### Why there is no audio today

KRdp doesn't support audio yet. The desktop itself is fine:
PipeWire and WirePlumber run in the container and apps can play sound.
Nothing carries that sound to the RDP client.

- KRdp 6.8.4 (the version in the image), `src/RdpConnection.cpp`:

  ```cpp
  // TODO: Implement audio support
  freerdp_settings_set_bool(settings, FreeRDP_AudioPlayback, false);
  ```

- KRdp `master` (6.8.80) has the same TODO.
- The original linuxserver/docker-rdesktop had sound because xrdp
  implements audio itself (via pulseaudio-module-xrdp). xrdp can't run a
  Plasma 6.8 session, which is Wayland-only, so that route is closed.

### Upstream work: KRdp MR !239

[plasma/krdp!239, "Add audio redirection (rdpsnd output + audin input)"](https://invent.kde.org/plasma/krdp/-/merge_requests/239)
by Nick Haghiri.

| | |
|---|---|
| State | Open, not a draft |
| Created / last updated | 2026-08-27 / 2026-12-14 |
| CI | Passing (latest pipeline 2026-12-14) |
| Mergeability | No conflicts with `master`; blocked on unresolved review discussions |
| Size | 3 commits, about 1,260 added lines |

What it adds:

- **Output (rdpsnd / MS-RDPEA):** creates a virtual "Remote Desktop"
  PipeWire sink, makes it the default output, and streams the sink's
  monitor to the client. Codec preference is AAC, then Opus, then PCM.
  Encoding goes through FreeRDP's own audio DSP (`freerdp_dsp_encode`,
  usually FFmpeg-backed), not a direct FFmpeg or libopus dependency. If the
  KRdp process dies, WirePlumber falls back to the previous default sink.
- **Input (audin / MS-RDPEAI):** the client's microphone appears as a
  virtual PipeWire source, created only when the client asks for it
  (e.g. mstsc's "Record from this computer").
- Drops stale audio when the client falls more than 300 ms behind (using
  rdpsnd `ConfirmBlock`).
- Closes the rdpsnd channel after a stretch of digital silence and reopens
  it when sound comes back.
- Design follows GNOME Remote Desktop: native PipeWire streams, audio sent
  as PipeWire delivers it.

Files touched: `src/AudioStream.{cpp,h}`, `src/AudinStream.{cpp,h}`,
`src/AudioEncoder.{cpp,h}`, `src/PipeWireStreamUtils_p.h`,
`src/RdpConnection.{cpp,h}`, `src/CMakeLists.txt`, `CMakeLists.txt`.

### Feasibility of carrying the patch ourselves

Checked by applying `https://invent.kde.org/plasma/krdp/-/merge_requests/239.patch`
to the `v6.8.4` source tarball:

- Every file applies cleanly except `src/RdpConnection.cpp`. There, two
  hunks are rejected (one per audio commit), and each just adds one member
  to the private connection struct:

  ```cpp
  std::unique_ptr<AudioStream> audioStream;   // commit 1
  std::unique_ptr<AudinStream> audinStream;   // commit 2
  ```

  They fail only because 6.8.4's surrounding lines differ from `master`'s.
  Fixing them by hand is trivial.
- Build dependencies match: v6.8.4 and `master` both need Qt ≥ 6.11,
  KF6 ≥ 6.30, and FreeRDP ≥ 3.1, all of which Arch already ships. Building
  `master` plus the MR against Arch's libraries also looks feasible.
- Runtime requirements are already met. The MR needs PipeWire and
  WirePlumber in the session, and `session.sh` starts both.

To reproduce:

```sh
curl -sL https://invent.kde.org/plasma/krdp/-/archive/v6.8.4/krdp-v6.8.4.tar.gz | tar xz
curl -sL https://invent.kde.org/plasma/krdp/-/merge_requests/239.patch -o mr239.patch
cd krdp-v6.8.4 && git apply --reject ../mr239.patch   # inspect *.rej
```

### Proposed implementation

1. Add an `ENABLE_AUDIO` build arg, default `false`, so the default image
   stays stock KDE.
2. When it's enabled, add a builder stage in the Dockerfile that:
   - installs `base-devel cmake extra-cmake-modules git` plus KRdp's build
     deps (Qt6, KF6, `freerdp`, `pipewire`, `kpipewire`, `plasma-wayland-protocols`)
   - fetches the KRdp source matching the installed `krdp` package version,
     and applies a vendored copy of the MR patch with the two conflicts
     fixed (e.g. `patches/krdp-6.8-audio.patch`)
   - builds it and copies `krdpserver` and `libKRdp.so*` over the
     packaged ones in the final image.
3. Fail the build loudly if the patch doesn't apply, e.g. after Arch moves
   to a new Plasma version, rather than silently shipping without audio.
4. Add `ENABLE_AUDIO` to `docker-compose.yml` (`build.args`) and
   `.env.example`.
5. Test with FreeRDP (`/sound` for output, `/microphone` for input), KRDC
   (turn on its per-connection sound setting, currently off in the
   maintainer's saved connection), and Windows mstsc.
6. Document it in the README and drop "No audio redirection" from
   Limitations when built with audio.

### Risks and trade-offs

- **Unmerged code.** It may change in review or have bugs, and it isn't
  KDE-supported until it's merged.
- **Version coupling.** The patched KRdp must match the Plasma/KRdp version
  Arch ships, so every Plasma release can mean refreshing the patch.
- **Build time.** A compile stage adds a few minutes to a cold build
  (cached after that).
- **Exit plan.** Once !239, or an equivalent, lands in a KRdp release that
  Arch ships, delete the builder stage and the patch. Audio then works with
  the stock package.

### Fallback if the MR stalls

Stream audio outside RDP, for example PipeWire's PulseAudio-compatible
TCP server, or a separate Opus stream to a client-side player. This works
with any RDP client but needs a second connection and a second program on
the client, and audio and video can drift out of sync. Only worth doing if
!239 stops moving.
