#!/bin/bash
# Makes a release of the two Mac apps in build/dist/:
#
#   Ferry-<version>.dmg, Ferry-Host-<version>.dmg   each app with a link to /Applications
#   ferry-appcast.xml, ferry-host-appcast.xml       the update feeds, signed with the update key
#
# All four go to $FERRY_DOWNLOADS (Support/Release.conf), side by side; the
# apps look for updates there.
#
#   Scripts/package.sh
#   FERRY_NOTARY_PROFILE=<profile> Scripts/package.sh
#
# The apps are signed for distribution: Developer ID, hardened runtime,
# secure timestamp. With a notary profile the apps and the disk images are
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
fi
if [ -n "${FERRY_SPARKLE_KEY_FILE:-}" ]; then
    KEY=(--ed-key-file "$FERRY_SPARKLE_KEY_FILE")
else
    KEY=(--account "$FERRY_SPARKLE_ACCOUNT")
fi

FERRY_UPDATES=1 FERRY_SIGN_IDENTITY=$IDENTITY Scripts/build.sh

OUT=${FERRY_DIST:-build/dist}
mkdir -p "$OUT"

sign() { # <path> [codesign options...]
    local path=$1
    shift
    codesign --force "${SIGNING[@]}" "$@" --sign "$IDENTITY" "$path"
}

notarize() { # <file to submit>
    xcrun notarytool submit "$1" --keychain-profile "$FERRY_NOTARY_PROFILE" --wait
}

# <app name> <file name> <appcast name>
package() {
    local name=$1 file=$2 feed=$3
    local work
    work=$(mktemp -d "${TMPDIR:-/tmp}/ferry-package.XXXXXX")
    mkdir -p "$work/dmg" "$work/feed"
    local app="$work/dmg/$name.app"
    rsync -a "build/$name.app" "$work/dmg/"

    # From the inside out: what the app starts, Sparkle's parts, the app.
    for helper in "$app/Contents/Helpers/"*; do
        [ -f "$helper" ] && sign "$helper"
    done
    local fw="$app/Contents/Frameworks/Sparkle.framework"
    if [ -d "$fw" ]; then
        sign "$fw/Versions/B/Autoupdate"
        sign "$fw/Versions/B/Updater.app"
        sign "$fw"
    fi
    # Ferry records the microphone for the other Mac's apps.
    if [ "$name" = Ferry ]; then
        sign "$app" --entitlements Support/Client.entitlements
    else
        sign "$app"
    fi
    codesign --verify --deep --strict "$app"

    if [ -n "${FERRY_NOTARY_PROFILE:-}" ]; then
        ditto -c -k --keepParent "$app" "$work/notarize.zip"
        notarize "$work/notarize.zip"
        xcrun stapler staple "$app"
    fi

    local dmg="$OUT/$file-$FERRY_VERSION.dmg"
    ln -s /Applications "$work/dmg/Applications"
    hdiutil create -quiet -volname "$name $FERRY_VERSION" -srcfolder "$work/dmg" -format UDZO -ov "$dmg"
    if [ "$IDENTITY" != - ]; then
        codesign --force --timestamp --sign "$IDENTITY" "$dmg"
    fi
    if [ -n "${FERRY_NOTARY_PROFILE:-}" ]; then
        notarize "$dmg"
        xcrun stapler staple "$dmg"
    fi

    # The feed lists this release only: its disk image is the one next to it.
    cp "$dmg" "$work/feed/"
    "$SPARKLE_BIN/generate_appcast" "${KEY[@]}" --download-url-prefix "$FERRY_DOWNLOADS/" \
        --maximum-deltas 0 -o "$work/feed/appcast.xml" "$work/feed" > "$work/appcast.log" 2>&1 \
        || { cat "$work/appcast.log" >&2; exit 1; }
    cp "$work/feed/appcast.xml" "$OUT/$feed"
    echo "packaged: $dmg, $OUT/$feed"
}

package "Ferry Host" Ferry-Host ferry-host-appcast.xml
package "Ferry" Ferry ferry-appcast.xml
echo "release $FERRY_VERSION ($FERRY_BUILD) in $OUT/; it goes to $FERRY_DOWNLOADS/"
[ -n "${FERRY_NOTARY_PROFILE:-}" ] || echo "not notarized: another Mac will refuse to open these until FERRY_NOTARY_PROFILE is given"
