#!/bin/sh
# Compile and run the import write-and-undo checks against the real
# ImportChange.swift. Exits non-zero on failure.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test import-change-tests \
    "$ROOT/MockTab/Settings/SettingKey.swift" \
    "$ROOT/MockTab/Driver/Injection/TouchdownGuard.swift" \
    "$ROOT/MockTab/Settings/Serialization/ConfigurationArchive.swift" \
    "$ROOT/MockTab/Settings/Serialization/ConfigurationText.swift" \
    "$ROOT/MockTab/Settings/Serialization/ImportChange.swift" \
    "$DIR/main.swift"
"$TEST_BIN"
