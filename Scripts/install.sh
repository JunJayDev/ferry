#!/bin/bash
# Installs Paperboat on this Mac: copies Paperboat.app (with Paperboat Host inside) into
# /Applications. Run Scripts/build.sh first.
#
# A Paperboat Host that runs from the installed Paperboat (sharing is on) is quit
# before the copy and opened again after it. A stand-alone Paperboat Host.app
# from before Paperboat carried it is left where it is; the script says what to
# do with it.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -d build/Paperboat.app ] || { echo "build/Paperboat.app is missing; run Scripts/build.sh" >&2; exit 1; }
# A copy under another bundle identifier (before the switch to
# com.whyeung.ferry) is replaced only with PAPERBOAT_SWITCH_IDENTIFIERS=1: its
# settings are copied over at the first launch, but the microphone and the
# local network must be allowed again.
NEW_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' build/Paperboat.app/Contents/Info.plist)
OLD_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' /Applications/Paperboat.app/Contents/Info.plist 2>/dev/null || true)
if [ -n "$OLD_ID" ] && [ "$OLD_ID" != "$NEW_ID" ] && [ "${PAPERBOAT_SWITCH_IDENTIFIERS:-0}" != 1 ]; then
    echo "/Applications/Paperboat.app is $OLD_ID, this build is $NEW_ID. Run with PAPERBOAT_SWITCH_IDENTIFIERS=1 to switch." >&2
    exit 1
fi
HELPER="/Applications/Paperboat.app/Contents/Library/LoginItems/Paperboat Host.app"
HOST_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "build/Paperboat.app/Contents/Library/LoginItems/Paperboat Host.app/Contents/Info.plist")
# Quit the installed copy so the files can be replaced. By its path: other
# processes are called Paperboat too (the iOS app in the simulator, test runs).
pkill -f "^/Applications/Paperboat.app/Contents/MacOS/Paperboat" || true
# Paperboat Host from inside it: the one macOS started as Paperboat's login item, or
# one opened otherwise.
HOST_RAN=0
if launchctl print "gui/$(id -u)/$HOST_ID" 2>/dev/null | grep -q 'pid =' || pgrep -qf "^$HELPER/"; then
    HOST_RAN=1
    launchctl kill SIGTERM "gui/$(id -u)/$HOST_ID" 2>/dev/null || true
    pkill -f "^$HELPER/" || true
    for _ in $(seq 1 20); do
        launchctl print "gui/$(id -u)/$HOST_ID" 2>/dev/null | grep -q 'pid =' || pgrep -qf "^$HELPER/" || break
        sleep 0.25
    done
fi
rsync -a --delete build/Paperboat.app /Applications/
echo "installed /Applications/Paperboat.app"
if [ "$HOST_RAN" = 1 ]; then
    open -g "$HELPER"
    echo "opened Paperboat Host again"
fi

# Paperboat Host from before Paperboat carried it.
for old in "/Applications/Paperboat Host.app" "$HOME/Applications/Paperboat Host.app"; do
    [ -d "$old" ] || continue
    echo
    echo "A stand-alone Paperboat Host from an earlier version is at $old."
    echo "Paperboat now carries Paperboat Host inside it. Quit the old one (its menu bar item: Quit Paperboat Host, or Stop Sharing in newer ones),"
    echo "remove it from System Settings → General → Login Items, and move it to the Trash."
    echo "If this Mac shares its windows, then turn on Share This Mac's Windows in Paperboat's Settings (⌘,);"
    echo "the permissions it was given stay, as Paperboat Host keeps its identifier."
done
