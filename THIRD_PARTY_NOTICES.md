# Third-party notices

## seccomp-userns.json

`seccomp-userns.json` is a modified copy of Docker's default seccomp profile:

- Source: https://github.com/moby/profiles/blob/9ee3204f0d0cfa19ca2c6a7b0fcf5a2b353954ae/seccomp/default.json
  (moby/profiles commit `9ee3204f0d0cfa19ca2c6a7b0fcf5a2b353954ae`)
- Copyright: Docker, Inc. and the Moby project contributors
- License: Apache License 2.0. The full text is in
  [`LICENSES/Apache-2.0.txt`](LICENSES/Apache-2.0.txt). This file, not the
  repository's MIT `LICENSE`, governs `seccomp-userns.json`.

### Changes made

The upstream profile allows `clone`, `clone3`, `setns` and `unshare` freely
only for containers with `CAP_SYS_ADMIN`. Without it, `clone` is restricted
by a flag mask and `clone3` fails with `ENOSYS`. These changes were made:

1. Removed `clone`, `clone3`, `setns` and `unshare` from the
   `CAP_SYS_ADMIN`-gated allow rule.
2. Removed the two flag-masked `clone` rules (one for most architectures,
   one for s390/s390x).
3. Removed the rule that makes `clone3` return `ENOSYS`.
4. Added one rule allowing `clone`, `clone3`, `setns` and `unshare`
   unconditionally. It's marked with a `comment` field starting
   `docker-rdesktop-ng:`.

Everything else is unchanged. The effect is that unprivileged processes in
the container can create user, PID and network namespaces, which
Chromium/Electron apps need for their sandbox.
