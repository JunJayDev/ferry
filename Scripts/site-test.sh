#!/bin/bash
# Tests the website: builds it, serves it on this Mac and drives it in the
# installed Chrome, headless (Tests/site/drive.mjs): the demo under the
# headline by pointer, keyboard and touch, the language redirect, reduced
# motion, the privacy and support pages, every link between the pages, and
# no sideways scrolling at any width. It drives the site built with every
# address in site.json empty (into build/site-empty/), and checks the links
# that are hidden then in a build with all of them filled in (into
# build/site-filled/); the real website/site.json is only built. Pictures of
# the pages go to build/evidence/site/.
#
#   Scripts/site-test.sh
#   FERRY_SITE_TEST_BROWSER=webkit Scripts/site-test.sh
#
# Needs Node and Google Chrome. The first run installs the browser driver
# (playwright-core, which downloads no browser) into Tests/site/node_modules.
# The second form runs the same in WebKit, Safari's engine; that one is
# downloaded once, about 100 MB into ~/Library/Caches/ms-playwright, with
#   (cd Tests/site && npx playwright-core install webkit)
set -euo pipefail
cd "$(dirname "$0")/.."

Scripts/site.py
EMPTY=build/site-empty
FILLED=build/site-filled
python3 - "$EMPTY.json" "$FILLED.json" <<'EOF'
import json, sys
site = json.load(open("website/site.json"))
site.update(version="", ferry_download="", app_store="", github="", contact="")
json.dump(site, open(sys.argv[1], "w"))
site.update(version="1.0", ferry_download="https://github.com/example/ferry/releases/download/v{version}/Ferry.zip",
            app_store="https://apps.apple.com/app/id0000000000", github="https://github.com/example/ferry",
            contact="support@example.com")
json.dump(site, open(sys.argv[2], "w"))
EOF
for variant in "$EMPTY" "$FILLED"; do
    FERRY_SITE_JSON="$variant.json" FERRY_SITE_OUT="$variant" Scripts/site.py >/dev/null
    mv "$variant.json" "$variant/site.json"
done
[ -d Tests/site/node_modules/playwright-core ] ||
    npm install --prefix Tests/site --no-save --no-package-lock --silent playwright-core

PORT=${FERRY_SITE_TEST_PORT:-4174}
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$EMPTY" >/dev/null 2>&1 &
SERVER=$!
trap 'kill $SERVER 2>/dev/null' EXIT
for _ in 1 2 3 4 5 6 7 8 9 10; do
    curl -s -o /dev/null "http://127.0.0.1:$PORT/" && break
    sleep 0.3
done
node Tests/site/drive.mjs "http://127.0.0.1:$PORT/" "$EMPTY" build/evidence/site "$FILLED"
