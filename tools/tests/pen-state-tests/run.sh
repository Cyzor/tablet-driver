#!/bin/sh
# Compile and run the pen state checks against the real PenState.swift, and
# those for ModifierMismatchTrail.swift.
# Exits non-zero on failure.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test pen-state-tests "$ROOT/MockTab/Driver/Injection/PenState.swift" \
    "$ROOT/MockTab/Driver/Injection/ModifierMismatchTrail.swift" "$DIR/main.swift"
"$TEST_BIN"
