#!/bin/bash
# Builds and runs wacom-key-order, which checks a Wacom tablet's key order
# against the Buttons pane's control map one key at a time. Keep MockTab
# running. The terminal needs Input Monitoring.
#
# Usage: tools/hardware-check/key-order.sh [--out <dir>]
#        tools/hardware-check/key-order.sh --build-only
set -euo pipefail

ROOT="$(git -C "$(dirname "$0")/../.." rev-parse --show-toplevel)"
HERE="$ROOT/tools/hardware-check"
WORK="${MOCKTAB_HWCHECK_WORK:-/tmp/mocktab-hwcheck}"
KIT="${MOCKTAB_HWCHECK_KIT:-$WORK/tabletkit}"
FIGURES="$ROOT/MockTab/Figures"
SETTINGS="$ROOT/MockTab/Settings"
# The files MockTabTests compiles for the control map.
SOURCES=("$HERE/wacom-key-order.swift" "$FIGURES/TabletControlMap.swift" "$FIGURES/TabletLayoutIdentity.swift"
         "$FIGURES/TabletLayoutTable.swift" "$FIGURES/TabletFigure.swift" "$SETTINGS/Model/TabletOrientation.swift"
         "$SETTINGS/Model/ButtonBinding.swift" "$SETTINGS/Serialization/UnknownFieldsCodec.swift")

mkdir -p "$WORK/bin" "$KIT"
# Same TabletKit build and override as hardware-check.sh.
if [[ -z "${MOCKTAB_HWCHECK_KIT:-}" ]] && [[ ! -f "$KIT/libTabletKit.a" || -n $(find "$ROOT/TabletKit/Sources/TabletKit" -name '*.swift' -newer "$KIT/libTabletKit.a") ]]; then
    echo "key-order: building TabletKit"
    swiftc -O -parse-as-library -module-name TabletKit -package-name TabletKit -emit-module \
        -emit-module-path "$KIT/TabletKit.swiftmodule" -emit-library -static -o "$KIT/libTabletKit.a" \
        $(find "$ROOT/TabletKit/Sources/TabletKit" -name '*.swift')
    rm -f "$WORK/bin/wacom-key-order"
fi
BIN="$WORK/bin/wacom-key-order"
if [[ ! -x "$BIN" || -n $(find "${SOURCES[@]}" -newer "$BIN") ]]; then
    swiftc -O -parse-as-library -I "$KIT" -L "$KIT" -lTabletKit "${SOURCES[@]}" -o "$BIN"
fi
[[ "${1:-}" == "--build-only" ]] && exit 0
exec "$BIN" "$@"
