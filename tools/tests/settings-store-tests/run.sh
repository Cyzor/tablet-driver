#!/bin/sh
# Compare SettingsStore with the routing rules it replaced, on generated
# domains. Optional arguments: rounds (default 400) and seed.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test settings-store-tests \
    "$ROOT/MockTab/Settings/SettingsStore.swift" \
    "$ROOT/MockTab/Settings/LegacySettingsRules.swift" \
    "$ROOT/MockTab/Settings/SettingsRules.swift" \
    "$ROOT/MockTab/Settings/SettingKey.swift" \
    "$DIR/oracle.swift" "$DIR/main.swift"
"$TEST_BIN" "$@"
