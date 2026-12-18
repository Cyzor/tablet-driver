#!/bin/sh
# Compile and run the older-file import checks: a format-2 file read by the
# real LegacyConfigurationReader.swift, converted by
# ConfigurationArchive+OlderFormat.swift, then planned and written by
# ConfigurationArchive.swift. Reuses configuration-display-region-tests' stubs
# for the types only `parse` needs. Exits non-zero on failure.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test older-format-import-tests \
    "$ROOT/MockTab/Settings/SettingKey.swift" \
    "$ROOT/MockTab/Driver/Injection/TouchdownGuard.swift" \
    "$ROOT/MockTab/Settings/Serialization/ConfigurationArchive.swift" \
    "$ROOT/MockTab/Settings/Serialization/ConfigurationArchive+OlderFormat.swift" \
    "$ROOT/MockTab/Settings/Serialization/ConfigurationText.swift" \
    "$ROOT/MockTab/Settings/Serialization/LegacyConfigurationReader.swift" \
    "$ROOT/MockTab/Settings/Model/ButtonBinding.swift" \
    "$ROOT/MockTab/Settings/Model/ControlSlot.swift" \
    "$ROOT/MockTab/Settings/Model/RotaryConfig.swift" \
    "$ROOT/MockTab/Settings/Serialization/UnknownFieldsCodec.swift" \
    "$ROOT/MockTab/Settings/Model/BezierCurve.swift" \
    "$DIR/../configuration-display-region-tests/StubTypes.swift" \
    "$DIR/main.swift"
"$TEST_BIN"
