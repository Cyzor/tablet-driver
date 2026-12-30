#!/bin/sh
# Compile and run checks that several pens can show and take edits at once, against
# the real TabletSettings: each edit saves to its own pen, and pens that share a value agree.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test tool-window-settings-tests --kit \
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
    "$DIR/stub.swift" "$DIR/main.swift"
"$TEST_BIN"
