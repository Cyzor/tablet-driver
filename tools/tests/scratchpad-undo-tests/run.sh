#!/bin/sh
# MockTab — native macOS driver for supported drawing tablets
# SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Compile and run the Scratchpad undo checks against the real
# ScratchpadCanvas.swift, with a stand-in TabletManager. Exits non-zero on
# failure.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/../lib.sh"

swift_test scratchpad-undo-tests --kit \
    "$ROOT/MockTab/UI/Panes/Scratchpad/ScratchpadCanvas.swift" \
    "$DIR/TabletManagerStub.swift" "$DIR/main.swift"
"$TEST_BIN"
