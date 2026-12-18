#!/bin/bash
# Tries the automatic update on this Mac alone, against a feed on 127.0.0.1.
#
#   Scripts/update-test.sh
#
# Makes an update key for this run only (a file, never the keychain), packages
# an older release (0.9.0, build 900) and a newer one (0.9.1, build 901) with
# Scripts/package.sh, signed with the Developer ID (see below), and serves the
# newer one's disk image and appcast on 127.0.0.1. Each release must be one disk image and one feed,
# with Paperboat Host inside Paperboat at the release's version and without a feed of
# its own. Then, from the older release's Paperboat:
#
# 1. `--update-test`: the app menu's 检查更新… opens Sparkle's window, which
#    must name 0.9.1. The app captures its own windows.
# 2. A Mac that only shares its windows: sharing on, Paperboat Host has Paperboat
#    look for updates in the background after 6 seconds (the test's
#    `updateCheckDelay`, `defaults write com.whyeung.ferry.updatetest.host`);
#    `Paperboat --update-in-background` installs 0.9.1 without a window, and
#    Paperboat Host starts again from the new bundle. Paperboat and Paperboat Host must
#    then both be 0.9.1. Sharing is turned off and the test settings are
#    deleted at the end. This registers a login item under the test
#    identifier for a moment (macOS may say so in a notification).
#
# The app runs under identifiers of its own (com.whyeung.ferry.updatetest),
# so the real app's settings and caches are not touched; Sparkle keeps what it
# keeps under those (~/Library/Preferences/com.whyeung.ferry.updatetest.plist),
# the same file every run. The logs go to a home folder of the run's own.
# Everything else lands in build/update-test/<time>/. At the end
# Scripts/build.sh builds the usual apps again.
set -euo pipefail
cd "$(dirname "$0")/.."
PORT=${PAPERBOAT_UPDATE_PORT:-8765}
RUN=build/update-test/$(date +%Y%m%d-%H%M%S)
mkdir -p "$RUN"/{key,old,new,installed,home,client}
RUN=$(cd "$RUN" && pwd)
OLD=0.9.0 OLD_BUILD=900 NEW=0.9.1 NEW_BUILD=901

SERVER=
SHARING=
cleanup() {
    [ -n "$SERVER" ] && kill "$SERVER" 2>/dev/null || true
    if [ -n "$SHARING" ]; then
        CFFIXED_USER_HOME="$RUN/home" "$RUN/installed/Paperboat.app/Contents/MacOS/Paperboat" --sharing off > /dev/null 2>&1 || true
        pkill -f "^$RUN/installed/Paperboat.app/Contents/Library/LoginItems/" 2>/dev/null || true
        defaults delete com.whyeung.ferry.updatetest.host 2>/dev/null || true
    fi
    hdiutil detach -quiet "$RUN/mnt" 2>/dev/null || true
}
trap cleanup EXIT

# A throwaway Ed25519 key: Sparkle reads the private half as the base64 of
# its 32-byte seed; the apps get the public half.
(umask 077; openssl genpkey -algorithm ed25519 -out "$RUN/key/private.pem")
openssl pkey -in "$RUN/key/private.pem" -outform DER | tail -c 32 | base64 > "$RUN/key/private.b64"
chmod 600 "$RUN/key/private.b64"
PUBLIC=$(openssl pkey -in "$RUN/key/private.pem" -pubout -outform DER | tail -c 32 | base64)

export PAPERBOAT_ID=com.whyeung.ferry.updatetest
# Earlier identifiers that never existed: nothing is copied from the real apps.
export PAPERBOAT_FORMER_ID=$PAPERBOAT_ID.none PAPERBOAT_FORMER_HOST_ID=$PAPERBOAT_ID.host.none
export PAPERBOAT_DOWNLOADS=http://127.0.0.1:$PORT
export PAPERBOAT_SPARKLE_PUBLIC_KEY=$PUBLIC PAPERBOAT_SPARKLE_KEY_FILE=$RUN/key/private.b64
# Signed with this Mac's Developer ID, without a timestamp (nothing goes to
# Apple): Sparkle installs only an update whose signature matches the
# installed app's, which two ad-hoc signatures never do. Without one, ad-hoc,
# and the background update (part 2) cannot install.
IDENTITY=${PAPERBOAT_UPDATE_TEST_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/{print $2; exit}')}
export PAPERBOAT_SIGN_IDENTITY=${IDENTITY:--} PAPERBOAT_SIGN_TIMESTAMP=none
PAPERBOAT_VERSION=$OLD PAPERBOAT_BUILD=$OLD_BUILD PAPERBOAT_DIST=$RUN/old Scripts/package.sh > "$RUN/package-old.log" 2>&1 \
    || { tail -20 "$RUN/package-old.log"; exit 1; }
PAPERBOAT_VERSION=$NEW PAPERBOAT_BUILD=$NEW_BUILD PAPERBOAT_DIST=$RUN/new Scripts/package.sh > "$RUN/package-new.log" 2>&1 \
    || { tail -20 "$RUN/package-new.log"; exit 1; }

RESULT=passed
# One disk image and one feed per release; Paperboat Host inside Paperboat, at the
# release's version, with no feed of its own.
for release in "old:$OLD:$OLD_BUILD" "new:$NEW:$NEW_BUILD"; do
    IFS=: read -r dir version build <<< "$release"
    files=$(ls "$RUN/$dir" | tr '\n' ' ')
    [ "$files" = "Paperboat-$version.dmg paperboat-appcast.xml " ] || { echo "FAILED: $dir release has $files" >&2; RESULT=failed; }
    hdiutil attach -quiet -nobrowse -readonly -mountpoint "$RUN/mnt" "$RUN/$dir/Paperboat-$version.dmg"
    helper="$RUN/mnt/Paperboat.app/Contents/Library/LoginItems/Paperboat Host.app"
    "$helper/Contents/MacOS/PaperboatHost" --version | tee "$RUN/host-version-$dir.txt"
    grep -q "$version ($build)" "$RUN/host-version-$dir.txt" || { echo "FAILED: Paperboat Host in the $dir release is not $version" >&2; RESULT=failed; }
    if /usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$helper/Contents/Info.plist" >/dev/null 2>&1; then
        echo "FAILED: Paperboat Host in the $dir release has an update feed" >&2
        RESULT=failed
    fi
    # The older Paperboat, taken out of its disk image as a person would.
    [ "$dir" = old ] && ditto "$RUN/mnt/Paperboat.app" "$RUN/installed/Paperboat.app"
    hdiutil detach -quiet "$RUN/mnt"
done
CLIENT_APP="$RUN/installed/Paperboat.app"
"$CLIENT_APP/Contents/MacOS/Paperboat" --version | tee "$RUN/client-version-before.txt"

python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$RUN/new" > "$RUN/server.log" 2>&1 &
SERVER=$!
sleep 1

# The menu item, Sparkle's window.
CFFIXED_USER_HOME="$RUN/home" "$CLIENT_APP/Contents/MacOS/Paperboat" --update-test "$RUN/client" \
    > "$RUN/client/stderr.log" 2>&1 &
CLIENT=$!
wait $CLIENT || true
cat "$RUN/client/result.json"

grep -q "\"found\" : \"$NEW ($NEW_BUILD)\"" "$RUN/client/result.json" || { echo "FAILED: the client did not find $NEW" >&2; RESULT=failed; }

# 2. A Mac that only shares its windows.
HOST_ID=$PAPERBOAT_ID.host
HELPER="$CLIENT_APP/Contents/Library/LoginItems/Paperboat Host.app"
STATUS="$RUN/home/Library/Application Support/Paperboat/host-status.json"
defaults write "$HOST_ID" updateCheckDelay -float 6
defaults write "$HOST_ID" updateCheckInterval -float 3600
defaults write "$HOST_ID" bundleCheckInterval -float 1
SHARING=1
# Opened first, with the run's home folder: the one macOS starts on
# registering then quits (one Paperboat Host from one place).
open -g --env CFFIXED_USER_HOME="$RUN/home" "$HELPER"
sleep 2
CFFIXED_USER_HOME="$RUN/home" "$CLIENT_APP/Contents/MacOS/Paperboat" --sharing on | tee "$RUN/sharing.txt"
for _ in $(seq 1 240); do
    python3 -c 'import json,os,sys; s=json.load(open(sys.argv[1])); os.kill(s["pid"], 0); sys.exit(0 if s.get("version") == sys.argv[2] else 1)' \
        "$STATUS" "$NEW ($NEW_BUILD)" 2>/dev/null && break
    sleep 0.5
done
"$CLIENT_APP/Contents/MacOS/Paperboat" --version | tee "$RUN/client-version-after.txt"
cat "$STATUS"; echo
grep -E "update(-in-background)?:|starting again" "$RUN/home/Library/Logs/Paperboat/client.log" "$RUN/home/Library/Logs/Paperboat/host.log" \
    | sed "s|$RUN/home/Library/Logs/Paperboat/||" | tee "$RUN/share-only.txt"
grep -q "$NEW ($NEW_BUILD)" "$RUN/client-version-after.txt" || { echo "FAILED: Paperboat was not updated in the background" >&2; RESULT=failed; }
grep -q "\"version\":\"$NEW ($NEW_BUILD)\"" "$STATUS" || { echo "FAILED: Paperboat Host did not start again at $NEW" >&2; RESULT=failed; }
grep -q "update-in-background: installing; quitting (windows shown: 0)" "$RUN/share-only.txt" || { echo "FAILED: the background update showed a window or did not install" >&2; RESULT=failed; }
# Still Paperboat's login item in the new bundle.
echo "after the update: $(CFFIXED_USER_HOME="$RUN/home" "$CLIENT_APP/Contents/MacOS/Paperboat" --sharing status)" | tee -a "$RUN/sharing.txt"
grep -q "after the update: enabled" "$RUN/sharing.txt" || { echo "FAILED: sharing is not on after the update" >&2; RESULT=failed; }
CFFIXED_USER_HOME="$RUN/home" "$CLIENT_APP/Contents/MacOS/Paperboat" --sharing off | tee -a "$RUN/sharing.txt"
pkill -f "^$HELPER/" 2>/dev/null || true
defaults delete "$HOST_ID" 2>/dev/null || true
SHARING=
echo "update test $RESULT: $RUN"

kill "$SERVER" 2>/dev/null || true
SERVER=
# Back to the usual apps in build/.
env -u PAPERBOAT_ID -u PAPERBOAT_FORMER_ID -u PAPERBOAT_FORMER_HOST_ID -u PAPERBOAT_DOWNLOADS -u PAPERBOAT_SPARKLE_PUBLIC_KEY -u PAPERBOAT_SPARKLE_KEY_FILE -u PAPERBOAT_SIGN_IDENTITY -u PAPERBOAT_SIGN_TIMESTAMP \
    Scripts/build.sh > "$RUN/build-after.log" 2>&1 || tail -5 "$RUN/build-after.log"
[ "$RESULT" = passed ]
