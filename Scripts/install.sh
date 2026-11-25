#!/bin/bash
# Installs Ferry on this Mac: copies Ferry.app (with Ferry Host inside) into
# /Applications. Run Scripts/build.sh first.
#
# A Ferry Host that runs from the installed Ferry (sharing is on) is quit
# before the copy and opened again after it. A stand-alone Ferry Host.app
# from before Ferry carried it is left where it is; the script says what to
# do with it.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -d build/Ferry.app ] || { echo "build/Ferry.app is missing; run Scripts/build.sh" >&2; exit 1; }
# A copy under another bundle identifier (before the switch to
# com.whyeung.ferry) is replaced only with FERRY_SWITCH_IDENTIFIERS=1: its
# settings are copied over at the first launch, but the microphone and the
# local network must be allowed again.
NEW_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' build/Ferry.app/Contents/Info.plist)
OLD_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' /Applications/Ferry.app/Contents/Info.plist 2>/dev/null || true)
if [ -n "$OLD_ID" ] && [ "$OLD_ID" != "$NEW_ID" ] && [ "${FERRY_SWITCH_IDENTIFIERS:-0}" != 1 ]; then
    echo "/Applications/Ferry.app is $OLD_ID, this build is $NEW_ID. Run with FERRY_SWITCH_IDENTIFIERS=1 to switch." >&2
    exit 1
fi
HELPER="/Applications/Ferry.app/Contents/Library/LoginItems/Ferry Host.app"
HOST_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "build/Ferry.app/Contents/Library/LoginItems/Ferry Host.app/Contents/Info.plist")
# Quit the installed copy so the files can be replaced. By its path: other
# processes are called Ferry too (the iOS app in the simulator, test runs).
pkill -f "^/Applications/Ferry.app/Contents/MacOS/Ferry" || true
# Ferry Host from inside it: the one macOS started as Ferry's login item, or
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
rsync -a --delete build/Ferry.app /Applications/
echo "installed /Applications/Ferry.app"
if [ "$HOST_RAN" = 1 ]; then
    open -g "$HELPER"
    echo "opened Ferry Host again"
fi

# Ferry Host from before Ferry carried it.
for old in "/Applications/Ferry Host.app" "$HOME/Applications/Ferry Host.app"; do
    [ -d "$old" ] || continue
    echo
    echo "A stand-alone Ferry Host from an earlier version is at $old."
    echo "Ferry now carries Ferry Host inside it. Quit the old one (its menu bar item: Quit Ferry Host, or Stop Sharing in newer ones),"
    echo "remove it from System Settings → General → Login Items, and move it to the Trash."
    echo "If this Mac shares its windows, then turn on Share This Mac's Windows in Ferry's Settings (⌘,);"
    echo "the permissions it was given stay, as Ferry Host keeps its identifier."
done
