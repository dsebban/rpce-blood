#!/bin/sh
# Show the browser over VNC so that a person can sign in to Gemini once. Ends with the window.
set -eu
profile="${SURF_BROWSER_PROFILE:-gemini}"
export DISPLAY=:9
# ~/.local/share/hemo links here; a volume made before surf used a browser has no such folder.
[ ! -d "${REPOPROMPT_STATE_DIR:-/nonexistent}" ] || mkdir -p -m 0700 "$REPOPROMPT_STATE_DIR/hemo"
Xvfb "$DISPLAY" -screen 0 1280x800x24 -nolisten tcp >/dev/null 2>&1 &
sleep 1
openbox >/dev/null 2>&1 &
password="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
umask 077
x11vnc -storepasswd "$password" /tmp/vnc-password >/dev/null 2>&1
x11vnc -display "$DISPLAY" -rfbport 5900 -rfbauth /tmp/vnc-password -forever -quiet >/dev/null 2>&1 &
echo "Open vnc://localhost:5900 with password: $password"
echo "Sign in to Gemini, then close the browser window."
hemo --profile "$profile" https://gemini.google.com/app
echo "Done. The sign-in is in profile '$profile' on the /state volume."
