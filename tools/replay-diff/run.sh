#!/bin/sh
# Replays recordings through TabletKit at a base revision and as it stands
# in the working tree, then lists every report the two decode differently.
# See main.swift's header for the inputs it reads.
#
# Usage: tools/replay-diff/run.sh [--base REF] [-n examples] [--keep DIR] input...
#
#   --base REF   TabletKit revision to compare with. Default HEAD, which
#                compares your uncommitted TabletKit changes.
#   -n N         Differences to print per recording. Default 5; 0 prints
#                only the counts.
#   --keep DIR   Also write both replays to DIR, as base.txt and new.txt.
#
# Exits 0 when nothing decodes differently, 1 when something does.
set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../.." && pwd)"
BASE=HEAD
EXAMPLES=5
KEEP=
while [ $# -gt 0 ]; do
    case "$1" in
        --base) BASE="$2"; shift 2 ;;
        -n) EXAMPLES="$2"; shift 2 ;;
        --keep) KEEP="$2"; shift 2 ;;
        -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        --) shift; break ;;
        -*) echo "replay-diff: unknown option $1" >&2; exit 2 ;;
        *) break ;;
    esac
done
[ $# -gt 0 ] || { echo "replay-diff: no inputs; see --help" >&2; exit 2; }

KIT_REPO="$ROOT/TabletKit"
SHA="$(git -C "$KIT_REPO" rev-parse --verify "$BASE^{commit}")"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

# The working tree, through the cache the test harnesses share.
NEW_KIT="$(sh "$DIR/../tests/build-tabletkit.sh")"

# The base, cached by commit so later runs against it skip the build.
BASE_KIT="${TMPDIR:-/tmp}/mocktab-replay-diff-cache/$SHA"
if [ ! -f "$BASE_KIT/libTabletKit.a" ]; then
    echo "Building TabletKit at ${SHA%"${SHA#????????}"} (about half a minute, once per revision)..." >&2
    mkdir -p "$T/base-src" "$T/base-kit"
    git -C "$KIT_REPO" archive "$SHA" Sources/TabletKit | tar -x -C "$T/base-src"
    find "$T/base-src/Sources/TabletKit" -name '*.swift' -print0 \
        | xargs -0 swiftc -O -emit-module -emit-library -static -module-name TabletKit -package-name TabletKit \
            -emit-module-path "$T/base-kit/TabletKit.swiftmodule" -o "$T/base-kit/libTabletKit.a"
    mkdir -p "$BASE_KIT"
    mv "$T/base-kit/TabletKit.swiftmodule" "$T/base-kit/libTabletKit.a" "$BASE_KIT/"
fi

for side in base new; do
    if [ "$side" = base ]; then KIT="$BASE_KIT"; else KIT="$NEW_KIT"; fi
    swiftc -O -package-name TabletKit -I "$KIT" -L "$KIT" -lTabletKit "$DIR/main.swift" -o "$T/replay-$side"
    "$T/replay-$side" "$@" > "$T/$side.txt"
done

if [ -n "$KEEP" ]; then
    mkdir -p "$KEEP"
    cp "$T/base.txt" "$T/new.txt" "$KEEP/"
fi

# Both sides replay the same events, so their lines pair up one to one
# unless routing changed how many notes a recording prints.
if [ "$(wc -l < "$T/base.txt")" -ne "$(wc -l < "$T/new.txt")" ]; then
    echo "The replays differ in length, so routing changed. Full diff:"
    diff "$T/base.txt" "$T/new.txt" || true
    exit 1
fi

paste -d '\n' "$T/base.txt" "$T/new.txt" | awk -v max="$EXAMPLES" '
    NR % 2 == 1 { old = $0; next }
    {
        new = $0
        if (old ~ /^== /) { label = old; shown = 0; recordings++; next }
        if (old ~ /^#/) reports++
        if (old == new) next
        changed++
        if (!(label in hit)) { hit[label] = 1; touched++ }
        if (shown < max) {
            if (shown == 0) print label
            print "  - " old
            print "  + " new
            shown++
        }
    }
    END {
        printf "%d recordings, %d reports replayed; ", recordings, reports
        if (changed == 0) { print "none decode differently." ; exit 0 }
        printf "%d lines differ in %d recordings.\n", changed, touched
        exit 1
    }'
