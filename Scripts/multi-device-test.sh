#!/bin/bash
# Several devices and several Macs at once, against FerryMock processes on
# this Mac (Tests/FerryClientKitTests/MockScenarioTests.swift): one device
# with two Macs, two devices on one Mac, a window taken by the later device,
# an older client losing its window, a fifth device turned away, a made-up
# proof hung up on, input left out while another device drags, and the mock
# as a host from before several devices (--single). Nothing on screen, no
# permissions; the mocks use ports 27420 to 27437.
#
#   Scripts/multi-device-test.sh [log-dir]      default build/evidence/scenarios
#
# Each scenario's folder in <log-dir> has the mocks' output and, per device
# connection, what it sent and was told.
set -euo pipefail
cd "$(dirname "$0")/.."
LOGS=${1:-build/evidence/scenarios}
mkdir -p "$LOGS"
case "$LOGS" in /*) ;; *) LOGS="$PWD/$LOGS" ;; esac
swift build --product FerryMock > /dev/null
FERRY_SCENARIOS=1 FERRY_SCENARIO_LOGS="$LOGS" swift test --filter MockScenarioTests 2>&1 \
    | grep -E "error:|passed \(|failed \(|Executed [0-9]+ tests" | sort -u
