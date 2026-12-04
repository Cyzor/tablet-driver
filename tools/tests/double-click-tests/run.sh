#!/bin/sh
# Compile and run the Double-Click Distance checks against the real
# DoubleClickJudge.swift. Exits non-zero on failure.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test double-click-tests "$ROOT/MockTab/Driver/Injection/DoubleClickJudge.swift" "$DIR/main.swift"
"$TEST_BIN"
