#!/bin/bash
# Copies Paperboat (with Paperboat Host inside) into the other Mac's /Applications,
# where people look for it, and the probe into its ~/Applications, and
# turns sharing that Mac's windows on there, which starts Paperboat Host now and
# at every login.
#
#   Scripts/deploy.sh [ssh-host] [-- host args...]     default ssh host: mini
#
# Host args, when given, start Paperboat Host with them this once (for example
# --pairing-signal); at the next login it starts without them.
#
# Also makes sure both Macs hold the same shared secret.
#
# It refuses to replace a host whose bundle identifier differs from the new
# build's (the switch to com.whyeung.ferry.host): macOS would then ask for
# Screen Recording and Accessibility again on the other Mac, where nobody may
# be. PAPERBOAT_SWITCH_IDENTIFIERS=1 does it anyway, with someone at that Mac.
#
# A stand-alone ~/Applications/Paperboat Host.app from before Paperboat carried it,
# and a ~/Applications/Paperboat.app from before Paperboat went into /Applications
# (2026-11-25), are quit and moved to that Mac's Trash.
set -euo pipefail
cd "$(dirname "$0")/.."

REMOTE=mini
if [ $# -gt 0 ] && [ "$1" != "--" ]; then REMOTE=$1; shift; fi
if [ $# -gt 0 ] && [ "$1" = "--" ]; then shift; fi

SUPPORT="$HOME/Library/Application Support/Paperboat"
mkdir -p "$SUPPORT"
if [ ! -s "$SUPPORT/secret" ]; then
    (umask 077; openssl rand -hex 32 > "$SUPPORT/secret")
    echo "created a new shared secret"
fi
ssh "$REMOTE" 'mkdir -p "$HOME/Library/Application Support/Paperboat" "$HOME/Applications"'
APPS=/Applications
scp -q -p "$SUPPORT/secret" "$REMOTE:Library/Application Support/Paperboat/secret"
ssh "$REMOTE" 'chmod 600 "$HOME/Library/Application Support/Paperboat/secret"'

HELPER_PATH="Paperboat.app/Contents/Library/LoginItems/Paperboat Host.app"
NEW_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "build/$HELPER_PATH/Contents/Info.plist")
# The host there now: inside Paperboat, or stand-alone from before.
OLD_ID=$(ssh "$REMOTE" "for app in \"$APPS/$HELPER_PATH\" \"\$HOME/Applications/$HELPER_PATH\" \"\$HOME/Applications/Paperboat Host.app\"; do
    [ -f \"\$app/Contents/Info.plist\" ] && /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' \"\$app/Contents/Info.plist\" 2>/dev/null && break; done" || true)
if [ -n "$OLD_ID" ] && [ "$OLD_ID" != "$NEW_ID" ] && [ "${PAPERBOAT_SWITCH_IDENTIFIERS:-0}" != 1 ]; then
    echo "The host on $REMOTE is $OLD_ID, this build is $NEW_ID: its permissions would have to be" \
        "granted again there. Run with PAPERBOAT_SWITCH_IDENTIFIERS=1 when someone is at that Mac." >&2
    exit 1
fi

# Quit the running host: the one macOS started as Paperboat's login item, and one
# opened otherwise (by `open`, or a stand-alone one). SIGTERM ends it as Quit
# in its menu does.
stop_host() {
    ssh "$REMOTE" "launchctl kill SIGTERM gui/\$(id -u)/$NEW_ID 2>/dev/null; pkill -x PaperboatHost;
        for i in \$(seq 1 20); do pgrep -qx PaperboatHost || launchctl print gui/\$(id -u)/$NEW_ID 2>/dev/null | grep -q 'pid =' || break; sleep 0.25; done" || true
}
stop_host
if ssh "$REMOTE" '[ -d "$HOME/Applications/Paperboat Host.app" ]'; then
    ssh "$REMOTE" 'mv "$HOME/Applications/Paperboat Host.app" "$HOME/.Trash/Paperboat Host $(date +%Y%m%d-%H%M%S).app"'
    echo "moved the stand-alone ~/Applications/Paperboat Host.app on $REMOTE to its Trash;" \
        "remove it from Login Items in System Settings there if it is still listed"
fi

# Paperboat from before in ~/Applications: its login item goes, it quits, and
# it goes to the Trash.
if ssh "$REMOTE" '[ -d "$HOME/Applications/Paperboat.app" ]'; then
    ssh "$REMOTE" 'open -n -g -j -W "$HOME/Applications/Paperboat.app" --args --sharing off; pkill -f "^$HOME/Applications/Paperboat.app/Contents/MacOS/Paperboat" || true
        mv "$HOME/Applications/Paperboat.app" "$HOME/.Trash/Paperboat $(date +%Y%m%d-%H%M%S).app"' || true
    stop_host
    echo "moved ~/Applications/Paperboat.app on $REMOTE to its Trash; Paperboat is in /Applications there now"
fi
# A Paperboat open there (its list) is quit, so that its files can be replaced.
ssh "$REMOTE" "pkill -f '^$APPS/Paperboat.app/Contents/MacOS/Paperboat' || true"
rsync -a --delete build/Paperboat.app "$REMOTE:$APPS/"
rsync -a --delete "build/Paperboat Probe.app" "$REMOTE:Applications/"

# Sharing on, from inside the logged-in session (`open`): Paperboat registers
# Paperboat Host as its login item, and macOS starts it.
ssh "$REMOTE" "open -n -g -j '$APPS/Paperboat.app' --args --sharing on"
sleep 4
if [ $# -gt 0 ]; then
    ARGS=""
    for a in "$@"; do ARGS="$ARGS $(printf '%q' "$a")"; done
    stop_host
    ssh "$REMOTE" "open -g \"$APPS/$HELPER_PATH\" --args$ARGS"
fi
STATE=$(ssh "$REMOTE" "'$APPS/Paperboat.app/Contents/MacOS/Paperboat' --sharing status" || true)
# Tell the client on this Mac where the host is.
HOSTNAME=$(ssh -G "$REMOTE" | awk '/^hostname /{print $2}')
# Under the identifier of the client installed here, else of this build's.
CLIENT=/Applications/Paperboat.app
[ -d "$CLIENT" ] || CLIENT=build/Paperboat.app
defaults write "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$CLIENT/Contents/Info.plist")" host "$HOSTNAME"
echo "deployed to $REMOTE ($HOSTNAME); sharing there: $STATE"
