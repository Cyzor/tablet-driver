#!/bin/sh
# Check that every Localizable.xcstrings key still appears in the code.
# Exits non-zero on failure.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
python3 -I "$DIR/check-catalog.py" "$DIR/../../.."
