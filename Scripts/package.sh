#!/bin/bash
# Makes a release of the Mac app in build/dist/:
#
#   Ferry-<version>.dmg     Ferry (with Ferry Host inside) and a link to /Applications
#   ferry-appcast.xml       the update feed, signed with the update key
# and writes the disk image's version and checksum into Casks/ferry.rb.
#
# Both go to $FERRY_DOWNLOADS (Support/Release.conf), side by side; Ferry
# looks for updates there. Ferry Host has no feed of its own: it is updated
# with the Ferry it lives in.
#
#   Scripts/package.sh
#   FERRY_NOTARY_PROFILE=<profile> Scripts/package.sh
#
# The app is signed for distribution: Developer ID, hardened runtime,
# secure timestamp. With a notary profile the app and the disk image are
# also notarized by Apple and stapled, so that they open on another Mac
# without a warning. That uploads them to Apple. <profile> is a notarytool
# keychain profile, made once with
#   xcrun notarytool store-credentials <profile> --apple-id <id> --team-id <team>
#
# The update key: Support/Release.conf holds the public half; the private
# half is read from the login keychain (item FERRY_SPARKLE_ACCOUNT, made by
# Sparkle's generate_keys), or from the file FERRY_SPARKLE_KEY_FILE names.
#
# FERRY_SIGN_IDENTITY=- signs ad-hoc and without a timestamp: a package for
# trying the update on this Mac only (Scripts/update-test.sh), never for
# anyone else.
#
# FERRY_SIGN_TIMESTAMP=none leaves the secure timestamp out of a Developer ID
# signature (nothing goes to Apple): also for tests on this Mac only. Sparkle
# installs an update only when its signature matches the installed app's, and
# two ad-hoc signatures never match, so the update test installs Developer
# ID packages made this way.
set -euo pipefail
cd "$(dirname "$0")/.."
source Support/Release.conf
SPARKLE_BIN=.build/artifacts/sparkle/Sparkle/bin

IDENTITY=${FERRY_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/{print $2; exit}')}
if [ -z "$IDENTITY" ]; then
    echo "Distribution needs a Developer ID Application certificate. Set FERRY_SIGN_IDENTITY." >&2
    exit 1
fi
if [ -z "$FERRY_SPARKLE_PUBLIC_KEY" ]; then
    echo "No update key: set FERRY_SPARKLE_PUBLIC_KEY in Support/Release.conf (README: \"The update key\")." >&2
    exit 1
fi
if [ "$IDENTITY" = - ]; then
    # The hardened runtime would refuse to load Sparkle: it only loads
    # libraries signed by the app's own team, and ad-hoc has none.
    SIGNING=(--timestamp=none)
    [ -n "${FERRY_NOTARY_PROFILE:-}" ] && { echo "An ad-hoc signature cannot be notarized." >&2; exit 1; }
else
    SIGNING=(--options runtime --timestamp)
    DMG_TIMESTAMP=--timestamp
    if [ "${FERRY_SIGN_TIMESTAMP:-}" = none ]; then
        SIGNING=(--options runtime --timestamp=none)
        DMG_TIMESTAMP=--timestamp=none
        [ -n "${FERRY_NOTARY_PROFILE:-}" ] && { echo "Notarization needs a secure timestamp." >&2; exit 1; }
    fi
fi
if [ -n "${FERRY_SPARKLE_KEY_FILE:-}" ]; then
    KEY=(--ed-key-file "$FERRY_SPARKLE_KEY_FILE")
else
    KEY=(--account "$FERRY_SPARKLE_ACCOUNT")
fi

FERRY_UPDATES=1 FERRY_SIGN_IDENTITY=$IDENTITY Scripts/build.sh
# A release connects only through pairing: the development secret's code
# (FERRY_DEV_SECRET, see Scripts/build.sh) must not be in it.
for exe in build/Ferry.app/Contents/MacOS/Ferry "build/Ferry.app/Contents/Library/LoginItems/Ferry Host.app/Contents/MacOS/FerryHost" \
           build/Ferry.app/Contents/Helpers/FerryDockTile; do
    # -a and the C locale: a plain grep finds nothing in a binary here.
    if LC_ALL=C grep -a -q "FERRY_DEV_SECRET build" "$exe"; then
        echo "package failed: $exe would accept the development secret" >&2
        exit 1
    fi
done

OUT=${FERRY_DIST:-build/dist}
mkdir -p "$OUT"
# An appcast from an earlier run is moved aside first: if this run fails
# before writing its own, an old feed must not sit next to the new disk image
# looking like this release's.
[ -f "$OUT/ferry-appcast.xml" ] && mv -f "$OUT/ferry-appcast.xml" "$OUT/ferry-appcast.xml.previous"

sign() { # <path> [codesign options...]
    local path=$1
    shift
    codesign --force "${SIGNING[@]}" "$@" --sign "$IDENTITY" "$path"
}

notarize() { # <file to submit>
    xcrun notarytool submit "$1" --keychain-profile "$FERRY_NOTARY_PROFILE" --wait
}

work=$(mktemp -d "${TMPDIR:-/tmp}/ferry-package.XXXXXX")
mkdir -p "$work/dmg" "$work/feed"
app="$work/dmg/Ferry.app"
rsync -a build/Ferry.app "$work/dmg/"

# From the inside out: Ferry Host, the Dock tiles' program, Sparkle's parts,
# then Ferry. Ferry records the microphone for the other Mac's apps.
sign "$app/Contents/Library/LoginItems/Ferry Host.app"
for helper in "$app/Contents/Helpers/"*; do
    [ -f "$helper" ] && sign "$helper"
done
fw="$app/Contents/Frameworks/Sparkle.framework"
sign "$fw/Versions/B/Autoupdate"
sign "$fw/Versions/B/Updater.app"
sign "$fw"
sign "$app" --entitlements Support/Client.entitlements
codesign --verify --deep --strict "$app"
# Ferry Host is never updated by itself.
if /usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$app/Contents/Library/LoginItems/Ferry Host.app/Contents/Info.plist" >/dev/null 2>&1; then
    echo "Ferry Host must not have an update feed" >&2
    exit 1
fi

if [ -n "${FERRY_NOTARY_PROFILE:-}" ]; then
    ditto -c -k --keepParent "$app" "$work/notarize.zip"
    notarize "$work/notarize.zip"
    xcrun stapler staple "$app"
fi

dmg="$OUT/Ferry-$FERRY_VERSION.dmg"
ln -s /Applications "$work/dmg/Applications"
hdiutil create -quiet -volname "Ferry $FERRY_VERSION" -srcfolder "$work/dmg" -format UDZO -ov "$dmg"
if [ "$IDENTITY" != - ]; then
    codesign --force "$DMG_TIMESTAMP" --sign "$IDENTITY" "$dmg"
fi
if [ -n "${FERRY_NOTARY_PROFILE:-}" ]; then
    notarize "$dmg"
    xcrun stapler staple "$dmg"
fi

# The Homebrew cask points at this disk image among the release's files on
# GitHub; its checksum is taken after stapling, which changes the file.
case "$FERRY_DOWNLOADS" in
https://github.com/*/releases/latest/download)
    sum=$(shasum -a 256 "$dmg" | cut -d' ' -f1)
    sed -i '' -E "s/^  version \".*\"/  version \"$FERRY_VERSION\"/; s/^  sha256 \".*\"/  sha256 \"$sum\"/" Casks/ferry.rb
    echo "Casks/ferry.rb: $FERRY_VERSION, $sum (copy it to the tap repository with the release)" ;;
esac

# The feed lists this release only: its disk image is the one next to it.
cp "$dmg" "$work/feed/"
"$SPARKLE_BIN/generate_appcast" "${KEY[@]}" --download-url-prefix "$FERRY_DOWNLOADS/" \
    --maximum-deltas 0 -o "$work/feed/appcast.xml" "$work/feed" > "$work/appcast.log" 2>&1 \
    || { cat "$work/appcast.log" >&2; exit 1; }
cp "$work/feed/appcast.xml" "$OUT/ferry-appcast.xml"
echo "packaged: $dmg, $OUT/ferry-appcast.xml"
echo "release $FERRY_VERSION ($FERRY_BUILD) in $OUT/; it goes to $FERRY_DOWNLOADS/"
[ -n "${FERRY_NOTARY_PROFILE:-}" ] || echo "not notarized: another Mac will refuse to open these until FERRY_NOTARY_PROFILE is given"
