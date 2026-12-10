#!/bin/sh
# Compile and run the misread pen serial checks against the real
# PenSerialMatch.swift. Exits non-zero on failure.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test pen-serial-match-tests "$ROOT/MockTab/Driver/Devices/PenSerialMatch.swift" "$DIR/main.swift"
"$TEST_BIN"
