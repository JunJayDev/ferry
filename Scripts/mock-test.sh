#!/bin/bash
# Runs a scripted test of the Mac client against the mock host on this Mac:
# no second Mac, no permissions, nobody's pointer.
#
#   Scripts/mock-test.sh <script.json> <dump-dir> [mock options...]
#
# The mock's output goes to <dump-dir>/mock.log. Run Scripts/build.sh first.
# The client is a copy of build/Paperboat.app under an identifier of its own
# (com.whyeung.ferry.test, Scripts/test-bundle.sh), which keeps its settings
# apart, with a home folder of its own (<dump-dir>/home) for its pairings and
# log: the installed Paperboat's are not touched. It has no Scripts/deploy.sh
# secret there, so it pairs with the mock, which allows it by itself. PAPERBOAT_MOCK_PORT picks the mock's
# port (7520).
set -euo pipefail
cd "$(dirname "$0")/.."
SCRIPT=$1
DUMP=$2
shift 2
mkdir -p "$DUMP"
case "$DUMP" in /*) ;; *) DUMP="$PWD/$DUMP" ;; esac
PORT=${PAPERBOAT_MOCK_PORT:-7520}
BIN=$(swift build -c release --show-bin-path)
APP=$(Scripts/test-bundle.sh build/Paperboat.app "$DUMP/app" com.whyeung.ferry.test)
mkdir -p "$DUMP/home"
"$BIN/PaperboatMock" --port "$PORT" "$@" > "$DUMP/mock.log" 2>&1 &
MOCK=$!
trap 'kill $MOCK 2>/dev/null || true' EXIT
sleep 1.5
CFFIXED_USER_HOME="$DUMP/home" "$APP/Contents/MacOS/Paperboat" --host localhost --port "$PORT" --dump "$DUMP" \
    --script "$SCRIPT" --pair --quit-after 60 --mute --quiet ${PAPERBOAT_CLIENT_ARGS:-} >/dev/null 2>&1 || true
echo "test finished: $SCRIPT"
