#!/bin/bash
# Copies a built app for a test run under a bundle identifier of its own:
# what it saves then never mixes with the real app's settings, and it copies
# nothing from an earlier identifier. Prints the copy's path.
#
#   Scripts/test-bundle.sh <app> <into-dir> <identifier>
#
# For example Scripts/test-bundle.sh build/Ferry.app build/mock com.whyeung.ferry.test.
# The copy has no update feed and is signed ad-hoc.
set -euo pipefail
APP=$1
DIR=$2
ID=$3
mkdir -p "$DIR"
COPY="$DIR/$(basename "$APP")"
rsync -a --delete "$APP/" "$COPY/"
PLIST="$COPY/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $ID" "$PLIST"
for key in FerryFormerBundleIdentifier SUFeedURL SUPublicEDKey SUEnableAutomaticChecks; do
    /usr/libexec/PlistBuddy -c "Delete :$key" "$PLIST" 2>/dev/null || true
done
codesign --force --deep --sign - "$COPY" 2>/dev/null
echo "$COPY"
