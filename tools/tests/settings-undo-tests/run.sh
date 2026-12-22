#!/bin/sh
# Compile and run the settings undo checks against the real TabletSettings:
# undo reverts an edit in the profile and app it was made in.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test settings-undo-tests --kit \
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
