#!/bin/bash
# Checks the microphone path on this Mac alone, against the mock host.
#
#   Scripts/mic-mock-test.sh [out-dir]
#
# 1. The client sends a 440 Hz tone in place of its microphone. The mock has
#    an app record from its made-up virtual microphone from 4 to 10 s and
#    from 14 to 22 s after the client connects, and measures what arrives;
#    between about 17.5 and 20.5 s the client's setting is off. The mock also
#    sends a 330 Hz tone as the remote apps' sound, played at level 0.
# 2. As if the system had refused the microphone: what the window list says.
# 3. A host without a virtual microphone: the menu, and its explanation.
#
# Nothing is heard and no permission is asked. The client runs as a bundle of
# its own (com.whyeung.ferry.test) with a home folder of its own, so the
# installed Paperboat's settings, pairings and log are not touched, and it does
# not take the keyboard. The mock listens on ports of its own (7520 and 7521
# unless PAPERBOAT_MOCK_PORT says otherwise) and is not advertised. Paperboat's
# window is captured by its window number into build/evidence/mic. The
# explanation for a host without a virtual microphone is a sheet, which
# brings the test client forward for a moment.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=${1:-build/mic-test}
PORT=${PAPERBOAT_MOCK_PORT:-7520}
mkdir -p "$OUT" build/evidence/mic
OUT=$(cd "$OUT" && pwd)
EVIDENCE=$(cd build/evidence/mic && pwd)

swift build --product Paperboat > "$OUT/build.log" 2>&1 && swift build --product PaperboatMock >> "$OUT/build.log" 2>&1 \
    || { tail -20 "$OUT/build.log"; exit 1; }
BIN=$(swift build --show-bin-path)

APP="$OUT/Paperboat Test.app"
mkdir -p "$APP/Contents/MacOS" "$OUT/home"
cp "$BIN/Paperboat" "$APP/Contents/MacOS/Paperboat"
sed 's#<string>com.whyeung.ferry</string>#<string>com.whyeung.ferry.test</string>#' Support/Client-Info.plist \
    > "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" 2>/dev/null
# No Bonjour, no Tailscale: only the address given.
echo '{"status": null, "hasApp": false}' > "$OUT/fixture.json"

MOCK=
trap '[ -n "$MOCK" ] && kill $MOCK 2>/dev/null || true' EXIT

# <name> <client script> <mock options...>
scenario() {
    local name=$1 script=$2
    shift 2
    local dir="$OUT/$name"
    mkdir -p "$dir"
    echo "$script" > "$dir/script.json"
    "$BIN/PaperboatMock" --port "$PORT" --name "Paperboat Mock (microphone test)" --mic-report "$dir/mic-report.json" "$@" \
        > "$dir/mock.log" 2>&1 &
    MOCK=$!
    sleep 1
    capture "$dir" &
    local capturing=$!
    CFFIXED_USER_HOME="$OUT/home" "$APP/Contents/MacOS/Paperboat" --host 127.0.0.1 --port "$PORT" --pair --quiet \
        --network-fixture "$OUT/fixture.json" --mic-tone 440 --volume 0 --dump "$dir/dump" \
        --script "$dir/script.json" --quit-after 60 $CLIENT_OPTIONS > "$dir/client.stderr" 2>&1 || true
    kill $capturing 2>/dev/null || true
    sleep 0.6
    kill $MOCK 2>/dev/null || true
    wait $MOCK 2>/dev/null || true
    MOCK=
}

# Each time the client draws its window list into the dump, the window
# itself is captured as well, with any sheet on it.
capture() {
    local dir=$1 seen=""
    while true; do
        for png in "$dir"/dump/*.png; do
            [ -f "$png" ] || continue
            local name
            name=$(basename "$png" .png)
            case " $seen " in *" $name "*) continue ;; esac
            seen="$seen $name"
            local id
            id=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['pickerWindow'])" "$dir/dump/$name.json" 2>/dev/null || echo 0)
            # A window on another Space cannot be captured: the app's own drawing then.
            local target="$EVIDENCE/$(basename "$dir")-$name.png"
            { [ "$id" != 0 ] && screencapture -x -o -l "$id" "$target" 2>/dev/null; } || cp "$png" "$target"
        done
        sleep 0.1
    done
}

CLIENT_OPTIONS=""
scenario 1-tone '[
  {"wait": 2.0}, {"dump": "1-before"}, {"snapshot": "1-before"},
  {"wait": 4.0}, {"dump": "2-recording"}, {"snapshot": "2-recording"},
  {"wait": 6.0}, {"dump": "3-stopped"},
  {"wait": 5.0}, {"dump": "4-recording-again"},
  {"microphone": false}, {"wait": 0.5}, {"dump": "5-setting-off"}, {"snapshot": "5-setting-off"},
  {"wait": 2.5}, {"microphone": true},
  {"wait": 1.0}, {"dump": "6-setting-on"},
  {"wait": 3.0}, {"dump": "7-end"},
  {"quit": true}
]' --sound 330 --microphone "BlackHole 2ch" --recording 4-10,14-22

CLIENT_OPTIONS="--mic-denied"
scenario 2-denied '[
  {"wait": 3.0}, {"dump": "1-wanted"}, {"snapshot": "1-wanted"},
  {"wait": 0.5}, {"quit": true}
]' --microphone "BlackHole 2ch" --recording 1-30

CLIENT_OPTIONS=""
scenario 3-no-device '[
  {"wait": 2.0}, {"dump": "1-none"},
  {"microphoneHelp": true}, {"wait": 1.0}, {"dump": "2-help"}, {"snapshot": "2-help"},
  {"wait": 0.5}, {"quit": true}
]' --recording 1-30

python3 - "$OUT" <<'EOF'
import json, sys, os
out = sys.argv[1]
for scenario in sorted(d for d in os.listdir(out) if os.path.isdir(os.path.join(out, d, "dump"))):
    print("== " + scenario)
    report = json.load(open(os.path.join(out, scenario, "mic-report.json")))
    print("mock received %d pieces, format %s; %d outside any recording" % (report["pieces"], report["format"], report["outside"]))
    if report["runs"]:
        print("pieces kept coming (s after hello): " + ", ".join("%.2f-%.2f" % tuple(run) for run in report["runs"]))
    for span in report["spans"]:
        print("recording %.2f-%s s: %d pieces (%.2f s), level %.4f, %.1f Hz, first %s s after the start, last %s s after the end, longest gap %.3f s, %d gaps over 100 ms, %d missing"
              % (span["start"], "%.2f" % span["end"] if "end" in span else "?", span["pieces"], span["seconds"], span["rms"],
                 span["frequency"], span.get("firstAfterStart", "-"), span.get("lastAfterEnd", "-"), span["maxGap"],
                 span["gapsOver100ms"], span["missing"]))
    dumps = os.path.join(out, scenario, "dump")
    for name in sorted(f for f in os.listdir(dumps) if f.endswith(".json")):
        state = json.load(open(os.path.join(dumps, name)))
        mic, audio = state["microphone"], state["audio"]
        print("%-18s mic %-10s open %-5s sent %4d, menu %s%s%s, list: %s | remote sound %d pieces, %.1f Hz, engine %s, played %s s"
              % (name[:-5], mic["status"], mic["open"], mic["pieces"], "on" if mic["menu"]["on"] else "off",
                 (" (" + mic["menu"]["subtitle"] + ")") if mic["menu"]["subtitle"] else "",
                 " + help item" if mic["menu"]["helpShown"] else "", mic["note"] or "-", audio["frames"],
                 audio["frequency"], audio.get("engineRunning"), "%.1f" % audio["playedSeconds"] if "playedSeconds" in audio else "-"))
EOF
