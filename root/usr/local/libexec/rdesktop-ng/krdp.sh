#!/bin/bash
# Started from Plasma's autostart once the session is up. Keeps KRdp running.
#
# Logins are checked with PAM against this user's Linux password
# (SystemUserEnabled in krdpserverrc), so change it with `passwd` and
# nothing secret ever appears on a command line.
kwriteconfig6 --file krdpserverrc --group General --key SystemUserEnabled true

args=(--plasma --port 3389
      --certificate "$HOME/.config/rdesktop-ng/ssl/cert.pem"
      --certificate-key "$HOME/.config/rdesktop-ng/ssl/key.pem")
if [[ -n "${RDP_QUALITY:-}" ]]; then
    args+=(--quality "$RDP_QUALITY")
fi

while true; do
    krdpserver "${args[@]}"
    echo "[rdesktop-ng] krdpserver exited ($?), restarting in 2s" >&2
    sleep 2
done
