#!/bin/sh
# Compile and run the capture-findings checks against the real source. This
# builds a small executable from CaptureModels.swift
# (which holds both the models and captureFindings) plus the test main.
# Exits non-zero on failure.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test capture-findings-tests --kit "$ROOT/MockTab/Diagnostics/CaptureModels.swift" "$ROOT/MockTab/Diagnostics/CaptureActivityProbe.swift" "$ROOT/MockTab/Diagnostics/LiveHIDDescriptorInspector.swift" "$DIR/CaptureFindingsTests.swift"
"$TEST_BIN"
