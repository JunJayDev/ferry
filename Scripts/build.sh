#!/bin/bash
# Builds the three apps into build/ and signs them.
#
#   Scripts/build.sh            release build
#   CONFIG=debug Scripts/build.sh
#
# Version, build number and bundle identifiers come from Support/Release.conf
# and are written into each app's Info.plist. Only with FERRY_UPDATES=1
# (Scripts/package.sh sets it) do Ferry and Ferry Host also get the update
# feed and Sparkle's public key; any other build never looks for updates.
#
# Signing uses a real identity when there is one: macOS ties the Screen
# Recording and Accessibility grants to the signature, and an ad-hoc signature
# changes with every build, which throws the grants away each time. The first
# "Developer ID Application" identity in the keychain is used, else the first
# "Apple Development" one, else an ad-hoc signature.
# FERRY_SIGN_IDENTITY names an identity; FERRY_SIGN_IDENTITY=- signs ad-hoc.
set -euo pipefail
cd "$(dirname "$0")/.."
source Support/Release.conf

CONFIG=${CONFIG:-release}
IDENTITY=${FERRY_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/{print $2; exit}')}
if [ -z "$IDENTITY" ]; then
    IDENTITY=$(security find-identity -v -p codesigning | awk '/Apple Development/{print $2; exit}')
fi
if [ -z "$IDENTITY" ] || [ "$IDENTITY" = "-" ]; then
    [ -z "$IDENTITY" ] && echo -n "No code signing identity found; " >&2
    IDENTITY=-
    echo "signing ad-hoc. macOS forgets Ferry Host's Screen Recording and" \
        "Accessibility permissions after every such build." >&2
fi
if [ "${FERRY_UPDATES:-0}" = 1 ] && [ -z "$FERRY_SPARKLE_PUBLIC_KEY" ]; then
    echo "FERRY_UPDATES=1 needs FERRY_SPARKLE_PUBLIC_KEY (Support/Release.conf)" >&2
    exit 1
fi

# Keep the compiler's full output in build/build.log; print only the errors.
mkdir -p build
if ! swift build -c "$CONFIG" > build/build.log 2>&1; then
    sed -E $'s/\x1b\\[[0-9;]*m//g' build/build.log | grep -E -A6 '(error|fatal):' | grep -vE '^(Failed frontend command|/Applications/Xcode)' | cut -c1-240 | head -80
    echo "build failed; full output: build/build.log" >&2
    exit 1
fi
BIN=$(swift build -c "$CONFIG" --show-bin-path)

SPARKLE=.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework

# Writes Release.conf's values into a copied Info.plist.
# <plist> <bundle identifier> <former identifier or -> <appcast name or ->
stamp() {
    local plist=$1 id=$2 former=$3 feed=$4
    pb() { /usr/libexec/PlistBuddy -c "$1" "$plist" >/dev/null; }
    put() { # <key> <type> <value>: added, or replaced when there
        /usr/libexec/PlistBuddy -c "Delete :$1" "$plist" >/dev/null 2>&1 || true
        pb "Add :$1 $2 $3"
    }
    put CFBundleIdentifier string "$id"
    put CFBundleShortVersionString string "$FERRY_VERSION"
    put CFBundleVersion string "$FERRY_BUILD"
    put LSMinimumSystemVersion string "$FERRY_MINIMUM_MACOS"
    [ "$former" != - ] && put FerryFormerBundleIdentifier string "$former"
    if [ "$feed" != - ] && [ "${FERRY_UPDATES:-0}" = 1 ]; then
        put SUFeedURL string "$FERRY_DOWNLOADS/$feed"
        put SUPublicEDKey string "$FERRY_SPARKLE_PUBLIC_KEY"
        put SUEnableAutomaticChecks bool true
    fi
    return 0
}

# <app name> <executable> <Info.plist> <bundle identifier> <former identifier or -> <appcast name or -> [helper executable]
bundle() {
    local app="build/$1.app"
    mkdir -p "$app/Contents/MacOS"
    cp "$BIN/$2" "$app/Contents/MacOS/$2"
    cp "$3" "$app/Contents/Info.plist"
    stamp "$app/Contents/Info.plist" "$4" "$5" "$6"
    # The icon the Info.plist names, kept in Support/.
    local icon
    icon=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$3" 2>/dev/null || true)
    if [ -n "$icon" ]; then
        mkdir -p "$app/Contents/Resources"
        cp "Support/$icon.icns" "$app/Contents/Resources/$icon.icns"
    fi
    # The Info.plist's texts in each language (Support/Localization/<Client
    # or Host>/<language>.lproj/InfoPlist.strings). Traditional Chinese gets
    # the simplified texts, as the interface does (Language in FerryKit).
    local texts
    texts="Support/Localization/$(basename "$3" -Info.plist)"
    if [ -d "$texts" ]; then
        mkdir -p "$app/Contents/Resources"
        rsync -a "$texts/" "$app/Contents/Resources/"
        rsync -a "$texts/zh-Hans.lproj/" "$app/Contents/Resources/zh-Hant.lproj/"
    fi
    # A program the app starts itself (Ferry's Dock tiles) is signed first:
    # the app's signature covers it.
    if [ -n "${7:-}" ]; then
        mkdir -p "$app/Contents/Helpers"
        cp "$BIN/$7" "$app/Contents/Helpers/$7"
        codesign --force --sign "$IDENTITY" "$app/Contents/Helpers/$7" 2>&1 | grep -v 'replacing existing signature' || true
    fi
    # The two apps link Sparkle (updates): embedded without the XPC services
    # only sandboxed apps need, and signed from the inside out.
    if otool -L "$app/Contents/MacOS/$2" | grep -q Sparkle.framework; then
        install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/MacOS/$2" 2>/dev/null || true
        mkdir -p "$app/Contents/Frameworks"
        rsync -a --delete --exclude XPCServices "$SPARKLE" "$app/Contents/Frameworks/"
        local fw="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
        for part in "$fw/Autoupdate" "$fw/Updater.app" "$app/Contents/Frameworks/Sparkle.framework"; do
            codesign --force --sign "$IDENTITY" "$part" 2>&1 | grep -v 'replacing existing signature' || true
        done
    fi
    codesign --force --sign "$IDENTITY" "$app" 2>&1 | grep -v 'replacing existing signature' || true
}

for exe in FerryHost Ferry FerryProbe FerryDockTile; do
    [ -x "$BIN/$exe" ] || { echo "build failed: $exe missing" >&2; exit 1; }
done
bundle "Ferry Host" FerryHost Support/Host-Info.plist "$FERRY_HOST_ID" "$FERRY_FORMER_HOST_ID" ferry-host-appcast.xml
bundle "Ferry" Ferry Support/Client-Info.plist "$FERRY_ID" "$FERRY_FORMER_ID" ferry-appcast.xml FerryDockTile
bundle "Ferry Probe" FerryProbe Support/Probe-Info.plist "$FERRY_PROBE_ID" - -
echo "built $FERRY_VERSION ($FERRY_BUILD): build/Ferry Host.app, build/Ferry.app, build/Ferry Probe.app"
