#!/bin/bash
# Copies a built app for a test run under a bundle identifier of its own:
# what it saves then never mixes with the real app's settings, and it copies
# nothing from an earlier identifier. Prints the copy's path.
#
#   Scripts/test-bundle.sh <app> <into-dir> <identifier>
#
# For example Scripts/test-bundle.sh build/Paperboat.app build/mock com.whyeung.ferry.test.
# The copy has no update feed and is signed ad-hoc. Paperboat Host inside a copy
# of Paperboat gets <identifier>.host, so that turning sharing on in a test copy
# registers a login item of its own, never the real one; Paperboat Host alone
# (its path inside build/Paperboat.app) can be copied as well.
set -euo pipefail
APP=$1
DIR=$2
ID=$3
mkdir -p "$DIR"
COPY="$DIR/$(basename "$APP")"
rsync -a --delete "$APP/" "$COPY/"
# <bundle> <identifier>
own() {
    local plist="$1/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $2" "$plist"
    for key in PaperboatFormerBundleIdentifier SUFeedURL SUPublicEDKey SUEnableAutomaticChecks; do
        /usr/libexec/PlistBuddy -c "Delete :$key" "$plist" 2>/dev/null || true
    done
}
own "$COPY" "$ID"
HELPER="$COPY/Contents/Library/LoginItems/Paperboat Host.app"
[ -d "$HELPER" ] && own "$HELPER" "$ID.host"
codesign --force --deep --sign - "$COPY" 2>/dev/null
echo "$COPY"
