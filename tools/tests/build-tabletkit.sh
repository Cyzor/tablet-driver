#!/bin/sh
# Build TabletKit once and cache it for the harnesses that link against it.
#
# TabletKit is compiled straight from source rather than located inside its
# SwiftPM .build directory. That layout is not stable across toolchains — newer
# ones emit libTabletKit.a and put the module beside the products, older ones
# emit no archive and use debug/Modules/ — so any `find` for it passes on one
# machine and fails on another. The harnesses therefore build what they need and
# depend on no SwiftPM output at all; they run correctly with .build absent.
# Whether the package itself builds is TabletKit's own `swift test` job.
#
# Three harnesses need this identical archive, so a full-suite run compiled the
# same ~13K lines three times. Output goes to a cache directory that outlives
# each harness's own mktemp dir. Every checkout on the Mac shares that cache,
# so it's reused only when the sources and compiler match the ones it was built
# from; file times can't tell one checkout's TabletKit from another's.
#
# Usage: build-tabletkit.sh [cache-dir]   → prints the directory holding
# TabletKit.swiftmodule and libTabletKit.a.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
SRC_DIR="$ROOT/TabletKit/Sources/TabletKit"
CACHE="${1:-${TMPDIR:-/tmp}/mocktab-testkit-cache}"
LIB="$CACHE/libTabletKit.a"
STAMP_FILE="$CACHE/sources.sha256"

# An empty submodule would otherwise pass on whatever the cache holds.
KIT_SRCS=$(find "$SRC_DIR" -name '*.swift' 2>/dev/null | LC_ALL=C sort)
if [ -z "$KIT_SRCS" ]; then
    echo "build-tabletkit: no TabletKit sources in $SRC_DIR; run: git submodule update --init" >&2
    exit 1
fi

# File names, contents, and compiler, so renames, deletions, and toolchain
# updates all count as changes.
STAMP=$({ echo "$KIT_SRCS" | sed "s|^$SRC_DIR/||"; cat $KIT_SRCS; xcrun swiftc --version 2>&1; } | shasum -a 256 | cut -d' ' -f1)

mkdir -p "$CACHE"

if [ ! -f "$LIB" ] || [ "$(cat "$STAMP_FILE" 2>/dev/null)" != "$STAMP" ]; then
    echo "Building TabletKit (about half a minute, once per change)..." >&2
    # Build into a temp dir and move it into place, so an interrupted or failed
    # compile can't leave a truncated archive that later runs treat as current.
    STAGE="$(mktemp -d)"
    trap 'rm -rf "$STAGE"' EXIT
    swiftc -O -emit-module -emit-library -static -module-name TabletKit -package-name TabletKit \
        -emit-module-path "$STAGE/TabletKit.swiftmodule" -o "$STAGE/libTabletKit.a" $KIT_SRCS
    mv "$STAGE/TabletKit.swiftmodule" "$CACHE/TabletKit.swiftmodule"
    mv "$STAGE/libTabletKit.a" "$LIB"
    echo "$STAMP" > "$STAMP_FILE"
fi

echo "$CACHE"
