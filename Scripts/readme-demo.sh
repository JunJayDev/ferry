#!/bin/bash
# Makes the README's animation, public/.github/assets/demo-{light,dark}.gif,
# from pictures of the real client on this Mac: no second Mac, nothing of the
# screen but Ferry's own windows. Both READMEs use the same English animation.
#
#   Scripts/readme-demo.sh [work-dir]          default build/readme-demo
#
# For each appearance, Scripts/mock-test.sh runs the client in English
# against the mock host's demo windows (FerryMock --demo) through
# Scripts/readme-demo.json, which takes pictures of the window list, the
# fetched windows and the bar (the "shots" step) and notes the menus. The
# client's windows show on this Mac's screen meanwhile. Scripts/readme-demo.swift
# then draws the frames around those pictures (wallpaper, menu bar, Dock,
# pointer) and ffmpeg makes them a GIF. The pictures and frames stay in
# <work-dir>/<light|dark>/.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=${1:-build/readme-demo}
mkdir -p "$WORK"
WORK=$(cd "$WORK" && pwd)
command -v ffmpeg > /dev/null || { echo "readme-demo: ffmpeg is needed (brew install ffmpeg)" >&2; exit 1; }
Scripts/build.sh
swiftc -O -o "$WORK/readme-demo" Scripts/readme-demo.swift
for appearance in light dark; do
    dir="$WORK/$appearance"
    mkdir -p "$dir"
    FERRY_CLIENT_ARGS="--appearance $appearance -AppleLanguages (en)" \
        Scripts/mock-test.sh Scripts/readme-demo.json "$dir" --demo --appearance "$appearance" > /dev/null
    "$WORK/readme-demo" "$dir" "$dir/frames" "$appearance" build/Ferry.app
    gif="public/.github/assets/demo-$appearance.gif"
    # Ordered dithering keeps what does not move the same from frame to
    # frame, so only what changes is stored again.
    ffmpeg -y -loglevel error -framerate 20 -i "$dir/frames/frame-%04d.png" \
        -vf "split[a][b];[a]palettegen=max_colors=256:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" \
        "$gif"
    echo "$gif: $(( $(stat -f%z "$gif") / 1024 )) KB"
done
