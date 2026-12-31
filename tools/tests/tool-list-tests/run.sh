#!/bin/sh
# Compile and run the checks on each tablet's list of pens and mice against the
# real DeviceRegistry.swift. Exits non-zero on failure.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test tool-list-tests --kit \
    "$ROOT/MockTab/Driver/Devices/DeviceRegistry.swift" \
    "$ROOT/MockTab/Driver/Devices/DeviceInstanceClaims.swift" \
    "$ROOT/MockTab/Driver/Devices/PenSerialMatch.swift" \
    "$DIR/stub.swift" \
    "$DIR/main.swift"
"$TEST_BIN"
