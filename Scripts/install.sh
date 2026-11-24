#!/bin/bash
# Installs the client on this Mac: copies Ferry.app into /Applications.
# Run Scripts/build.sh first.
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
# Quit the installed copy so the files can be replaced. By its path: other
# processes are called Ferry too (the iOS app in the simulator, test runs).
pkill -f "^/Applications/Ferry.app/Contents/MacOS/Ferry" || true
rsync -a --delete build/Ferry.app /Applications/
echo "installed /Applications/Ferry.app"
