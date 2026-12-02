#!/bin/sh
# Compile and run the settings catalog checks against the app's source.
# Pass exported defaults domains to check stored keys as well:
#   defaults export com.cyzor.mocktab /tmp/domain.plist
#   sh tools/tests/settings-catalog-tests/run.sh /tmp/domain.plist
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test settings-catalog-tests \
    "$ROOT/MockTab/Settings/SettingKey.swift" \
    "$ROOT/MockTab/Driver/Injection/TouchdownGuard.swift" \
    "$DIR/main.swift"
"$TEST_BIN" "$ROOT" "$@"
