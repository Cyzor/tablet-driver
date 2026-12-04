#!/bin/sh
# Check settings migration: every setting in every context reads the same
# after as before. Optional arguments: rounds of generated domains, then
# exported domains to check as well:
#   defaults export com.cyzor.mocktab /tmp/domain.plist
#   sh tools/tests/settings-migration-tests/run.sh 200 /tmp/domain.plist
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test settings-migration-tests \
    "$ROOT/MockTab/Settings/SettingKey.swift" \
    "$ROOT/MockTab/Settings/SettingsStore.swift" \
    "$ROOT/MockTab/Settings/LegacySettingsRules.swift" \
    "$ROOT/MockTab/Settings/SettingsRules.swift" \
    "$ROOT/MockTab/Settings/SettingsMigration.swift" \
    "$ROOT/MockTab/Settings/Serialization/SettingsBackup.swift" \
    "$ROOT/MockTab/App/DateStamp.swift" \
    "$TESTS/settings-store-tests/oracle.swift" \
    "$DIR/main.swift"
"$TEST_BIN" "$@"
