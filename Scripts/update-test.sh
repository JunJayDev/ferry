#!/bin/bash
# Tries the automatic update on this Mac alone, against a feed on 127.0.0.1.
#
#   Scripts/update-test.sh
#
# Makes an update key for this run only (a file, never the keychain), packages
# an older release (0.9.0, build 900) and a newer one (0.9.1, build 901) with
# Scripts/package.sh, signed ad-hoc, and serves the newer one's disk images
# and appcasts on 127.0.0.1. Then, from the older release's apps:
#
# 1. Ferry (`--update-test`): the app menu's 检查更新… opens Sparkle's window,
#    which must name 0.9.1. The app captures its own windows.
# 2. Ferry Host (`--update-test`): while a device counts as connected, the
#    menu's check downloads 0.9.1 and waits ("安装 0.9.1 并重新打开"); once
#    none is, it installs by itself. The installed copy must then say 0.9.1.
#
# The apps run under identifiers of their own (com.whyeung.ferry.updatetest),
# so the real apps' settings and caches are not touched; Sparkle keeps what it
# keeps under those (~/Library/Preferences/com.whyeung.ferry.updatetest*.plist,
# ~/Library/Caches/com.whyeung.ferry.updatetest.host), the same files every
# run. The logs go to a home folder of the run's own. The host opens no
# listener and is not started again after installing. Everything else lands
# in build/update-test/<time>/. At the end Scripts/build.sh builds the usual
# apps again.
set -euo pipefail
cd "$(dirname "$0")/.."
PORT=${FERRY_UPDATE_PORT:-8765}
RUN=build/update-test/$(date +%Y%m%d-%H%M%S)
mkdir -p "$RUN"/{key,old,new,installed,home,client,host}
RUN=$(cd "$RUN" && pwd)
OLD=0.9.0 OLD_BUILD=900 NEW=0.9.1 NEW_BUILD=901

SERVER=
HOST=
cleanup() {
    [ -n "$SERVER" ] && kill "$SERVER" 2>/dev/null || true
    [ -n "$HOST" ] && kill "$HOST" 2>/dev/null || true
    hdiutil detach -quiet "$RUN/mnt" 2>/dev/null || true
}
trap cleanup EXIT

# A throwaway Ed25519 key: Sparkle reads the private half as the base64 of
# its 32-byte seed; the apps get the public half.
(umask 077; openssl genpkey -algorithm ed25519 -out "$RUN/key/private.pem")
openssl pkey -in "$RUN/key/private.pem" -outform DER | tail -c 32 | base64 > "$RUN/key/private.b64"
chmod 600 "$RUN/key/private.b64"
PUBLIC=$(openssl pkey -in "$RUN/key/private.pem" -pubout -outform DER | tail -c 32 | base64)

export FERRY_ID=com.whyeung.ferry.updatetest
# Earlier identifiers that never existed: nothing is copied from the real apps.
export FERRY_FORMER_ID=$FERRY_ID.none FERRY_FORMER_HOST_ID=$FERRY_ID.host.none
export FERRY_DOWNLOADS=http://127.0.0.1:$PORT
export FERRY_SPARKLE_PUBLIC_KEY=$PUBLIC FERRY_SPARKLE_KEY_FILE=$RUN/key/private.b64 FERRY_SIGN_IDENTITY=-
FERRY_VERSION=$OLD FERRY_BUILD=$OLD_BUILD FERRY_DIST=$RUN/old Scripts/package.sh > "$RUN/package-old.log" 2>&1 \
    || { tail -20 "$RUN/package-old.log"; exit 1; }
FERRY_VERSION=$NEW FERRY_BUILD=$NEW_BUILD FERRY_DIST=$RUN/new Scripts/package.sh > "$RUN/package-new.log" 2>&1 \
    || { tail -20 "$RUN/package-new.log"; exit 1; }

# The older apps, taken out of their disk images as a person would.
for dmg in "$RUN/old/Ferry-$OLD.dmg" "$RUN/old/Ferry-Host-$OLD.dmg"; do
    hdiutil attach -quiet -nobrowse -readonly -mountpoint "$RUN/mnt" "$dmg"
    ditto "$RUN/mnt/"*.app "$RUN/installed/$(basename "$RUN/mnt/"*.app)"
    hdiutil detach -quiet "$RUN/mnt"
done
CLIENT_APP="$RUN/installed/Ferry.app"
HOST_APP="$RUN/installed/Ferry Host.app"
"$CLIENT_APP/Contents/MacOS/Ferry" --version | tee "$RUN/client-version-before.txt"
"$HOST_APP/Contents/MacOS/FerryHost" --version | tee "$RUN/host-version-before.txt"

python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$RUN/new" > "$RUN/server.log" 2>&1 &
SERVER=$!
sleep 1

# 1. The client: the menu item, Sparkle's window.
CFFIXED_USER_HOME="$RUN/home" "$CLIENT_APP/Contents/MacOS/Ferry" --update-test "$RUN/client" \
    > "$RUN/client/stderr.log" 2>&1 &
CLIENT=$!
wait $CLIENT || true
cat "$RUN/client/result.json"

# 2. The host: downloads while busy, installs once not.
touch "$RUN/host/busy"
# In Chinese whatever this Mac speaks: the checks below read the menu's texts.
CFFIXED_USER_HOME="$RUN/home" "$HOST_APP/Contents/MacOS/FerryHost" --update-test "$RUN/host" -AppleLanguages "(zh-Hans)" \
    > "$RUN/host/stderr.log" 2>&1 &
HOST=$!
sleep 2
echo '{"seq": 1, "press": "menu"}' > "$RUN/host/command.json"
for _ in $(seq 1 240); do
    grep -q "安装 $NEW" "$RUN/host/states.jsonl" 2>/dev/null && break
    sleep 0.25
done
sleep 3
if grep -q "正在安装" "$RUN/host/states.jsonl"; then
    echo "FAILED: the host installed while a device was connected" >&2
    exit 1
fi
# The device goes.
mv "$RUN/host/busy" "$RUN/host/was-busy"
for _ in $(seq 1 120); do
    kill -0 $HOST 2>/dev/null || break
    sleep 0.25
done
HOST=
for _ in $(seq 1 120); do
    "$HOST_APP/Contents/MacOS/FerryHost" --version 2>/dev/null | grep -q "$NEW ($NEW_BUILD)" && break
    sleep 0.5
done
cat "$RUN/host/states.jsonl"
"$HOST_APP/Contents/MacOS/FerryHost" --version | tee "$RUN/host-version-after.txt"

RESULT=passed
grep -q "\"found\" : \"$NEW ($NEW_BUILD)\"" "$RUN/client/result.json" || { echo "FAILED: the client did not find $NEW" >&2; RESULT=failed; }
grep -q "$NEW ($NEW_BUILD)" "$RUN/host-version-after.txt" || { echo "FAILED: the host was not updated" >&2; RESULT=failed; }
echo "update test $RESULT: $RUN"

kill "$SERVER" 2>/dev/null || true
SERVER=
# Back to the usual apps in build/.
env -u FERRY_ID -u FERRY_FORMER_ID -u FERRY_FORMER_HOST_ID -u FERRY_DOWNLOADS -u FERRY_SPARKLE_PUBLIC_KEY -u FERRY_SPARKLE_KEY_FILE -u FERRY_SIGN_IDENTITY \
    Scripts/build.sh > "$RUN/build-after.log" 2>&1 || tail -5 "$RUN/build-after.log"
[ "$RESULT" = passed ]
