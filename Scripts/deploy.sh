#!/bin/bash
# Copies the host (and the probe) to the other Mac and restarts the host there.
#
#   Scripts/deploy.sh [ssh-host] [-- host args...]     default ssh host: mini
#
# Also makes sure both Macs hold the same shared secret.
#
# It refuses to replace a host whose bundle identifier differs from the new
# build's (the switch to com.whyeung.ferry.host): macOS would then ask for
# Screen Recording and Accessibility again on the other Mac, where nobody may
# be. FERRY_SWITCH_IDENTIFIERS=1 does it anyway, with someone at that Mac.
set -euo pipefail
cd "$(dirname "$0")/.."

REMOTE=mini
if [ $# -gt 0 ] && [ "$1" != "--" ]; then REMOTE=$1; shift; fi
if [ $# -gt 0 ] && [ "$1" = "--" ]; then shift; fi

SUPPORT="$HOME/Library/Application Support/Ferry"
mkdir -p "$SUPPORT"
if [ ! -s "$SUPPORT/secret" ]; then
    (umask 077; openssl rand -hex 32 > "$SUPPORT/secret")
    echo "created a new shared secret"
fi
ssh "$REMOTE" 'mkdir -p "$HOME/Library/Application Support/Ferry" "$HOME/Applications"'
scp -q -p "$SUPPORT/secret" "$REMOTE:Library/Application Support/Ferry/secret"
ssh "$REMOTE" 'chmod 600 "$HOME/Library/Application Support/Ferry/secret"'

NEW_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "build/Ferry Host.app/Contents/Info.plist")
OLD_ID=$(ssh "$REMOTE" "/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' \"\$HOME/Applications/Ferry Host.app/Contents/Info.plist\" 2>/dev/null" || true)
if [ -n "$OLD_ID" ] && [ "$OLD_ID" != "$NEW_ID" ] && [ "${FERRY_SWITCH_IDENTIFIERS:-0}" != 1 ]; then
    echo "The host on $REMOTE is $OLD_ID, this build is $NEW_ID: its permissions would have to be" \
        "granted again there. Run with FERRY_SWITCH_IDENTIFIERS=1 when someone is at that Mac." >&2
    exit 1
fi

rsync -a --delete "build/Ferry Host.app" "build/Ferry Probe.app" "$REMOTE:Applications/"

# Quit the running host, then start the new one inside the logged-in session.
# It registers itself to start at login (FERRY_LOGIN_ITEM=off to not).
ARGS=" --login-item ${FERRY_LOGIN_ITEM:-on}"
for a in "$@"; do ARGS="$ARGS $(printf '%q' "$a")"; done
ssh "$REMOTE" "pkill -x FerryHost; sleep 0.5; open -g \"\$HOME/Applications/Ferry Host.app\" ${ARGS:+--args$ARGS}"
# Tell the client on this Mac where the host is.
HOSTNAME=$(ssh -G "$REMOTE" | awk '/^hostname /{print $2}')
# Under the identifier of the client installed here, else of this build's.
CLIENT=/Applications/Ferry.app
[ -d "$CLIENT" ] || CLIENT=build/Ferry.app
defaults write "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$CLIENT/Contents/Info.plist")" host "$HOSTNAME"
echo "deployed to $REMOTE ($HOSTNAME) and restarted Ferry Host"
