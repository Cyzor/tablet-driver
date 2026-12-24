#!/bin/sh
# Compile and run the snapshot rebuild checks against the real settings
# classes: a profile or app switch rebuilds the pen thread's snapshot once.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test snapshot-rebuild-tests --kit \
    "$ROOT"/MockTab/Settings/*.swift \
    "$ROOT"/MockTab/Settings/Model/*.swift \
    "$ROOT/MockTab/Settings/Serialization/UnknownFieldsCodec.swift" \
    "$ROOT/MockTab/Settings/Serialization/SettingsBackup.swift" \
    "$ROOT"/MockTab/Figures/*.swift \
    "$ROOT"/MockTab/Driver/Mapping/*.swift \
    "$ROOT/MockTab/Driver/Devices/DeviceInstanceClaims.swift" \
    "$ROOT/MockTab/Driver/Injection/TouchdownGuard.swift" \
    "$ROOT/MockTab/Driver/Injection/InjectionSnapshot.swift" \
    "$ROOT/MockTab/App/DateStamp.swift" \
    "$TESTS/settings-undo-tests/stub.swift" "$DIR/main.swift"
"$TEST_BIN"
