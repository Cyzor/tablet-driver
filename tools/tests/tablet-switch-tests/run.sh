#!/bin/sh
# Compile and run the tablet switch checks against the real TabletSwitch.swift.
# Exits non-zero on failure.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test tablet-switch-tests "$ROOT/MockTab/Driver/Devices/TabletSwitch.swift" "$DIR/main.swift"
"$TEST_BIN"
