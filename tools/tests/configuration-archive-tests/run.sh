#!/bin/sh
# Compile and run the configuration file checks: export, change, import, and
# compare, on generated settings and on any exported domains passed in:
#   defaults export com.cyzor.mocktab /tmp/domain.plist
#   sh tools/tests/configuration-archive-tests/run.sh /tmp/domain.plist
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test configuration-archive-tests \
    "$ROOT/MockTab/Settings/SettingKey.swift" \
    "$ROOT/MockTab/Driver/Injection/TouchdownGuard.swift" \
    "$ROOT/MockTab/Settings/Serialization/ConfigurationArchive.swift" \
    "$ROOT/MockTab/Settings/Serialization/ConfigurationText.swift" \
    "$DIR/main.swift"
"$TEST_BIN" "$@"
