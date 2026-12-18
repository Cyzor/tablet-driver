#!/bin/bash
# Compare an exported MockTab.app against the recorded size baseline.
#
# Warns when the executable or bundle grows more than 15 percent, or when the
# app links a framework the baseline doesn't list. Also prints each part's
# change (each architecture slice, the updater helper, the asset catalog,
# strings, Help, and the icon), so growth can be traced to its source; a part
# warns only past 100 KB, since a percentage would flag small edits to small
# files. It never fails the build; the release scripts call it so growth is
# seen at snapshot and release time.
#
# Usage:
#   tools/release/size-watch.sh <path/to/MockTab.app>            # compare
#   tools/release/size-watch.sh <path/to/MockTab.app> --update   # accept as new baseline
set -euo pipefail

APP="${1:?usage: size-watch.sh <MockTab.app> [--update]}"
BASELINE="${SIZE_BASELINE:-$(cd "$(dirname "$0")" && pwd)/size-baseline.txt}"
EXE="$APP/Contents/MacOS/MockTab"
RES="$APP/Contents/Resources"
LIMIT_PERCENT=15
PART_LIMIT_BYTES=102400

# Total bytes of the files `find` lists, exact rather than block-rounded.
bytes_of() { find "$@" -type f -exec stat -f %z {} + 2>/dev/null | awk '{t += $1} END {print t + 0}'; }

slice_bytes() {
    local tmp
    tmp=$(mktemp)
    if lipo "$EXE" -thin "$1" -output "$tmp" 2>/dev/null; then stat -f %z "$tmp"; else echo 0; fi
    rm -f "$tmp"
}

exe_bytes=$(stat -f %z "$EXE")
bundle_kb=$(du -sk "$APP" | cut -f1)
frameworks=$(otool -L "$EXE" | tail -n +2 | awk '{print $1}' | sed 's#.*/##' | sort -u)
parts=(
    "exe_arm64 $(slice_bytes arm64)"
    "exe_x86_64 $(slice_bytes x86_64)"
    "helpers_bytes $(bytes_of "$APP/Contents/Helpers")"
    "assets_car_bytes $(bytes_of "$RES/Assets.car")"
    "strings_bytes $(bytes_of "$RES" -path '*.lproj/*' -name '*.strings*')"
    "help_bytes $(bytes_of "$RES" -path '*.lproj/*' -name 'Help.md')"
    "icon_bytes $(bytes_of "$RES/AppIcon.icns")"
)

if [[ "${2:-}" == "--update" ]]; then
    {
        echo "exe_bytes $exe_bytes"
        echo "bundle_kb $bundle_kb"
        for p in "${parts[@]}"; do echo "$p"; done
        for f in $frameworks; do echo "link $f"; done
    } >"$BASELINE"
    echo "size-watch: baseline updated ($exe_bytes B executable, $bundle_kb KB bundle)"
    exit 0
fi

if [[ ! -f "$BASELINE" ]]; then
    echo "size-watch: no baseline; run with --update to record one"
    exit 0
fi

warned=0
check() {
    local name=$1 now=$2 was
    was=$(awk -v k="$name" '$1 == k {print $2}' "$BASELINE")
    if [[ ! "$was" =~ ^[1-9][0-9]*$ ]]; then
        echo "size-watch: WARNING no $name in the baseline; run with --update"
        warned=1
        return
    fi
    local pct=$(( (now - was) * 100 / was ))
    echo "size-watch: $name $was → $now (${pct}%)"
    if (( pct > LIMIT_PERCENT )); then
        echo "size-watch: WARNING $name grew more than ${LIMIT_PERCENT}%"
        warned=1
    fi
}
check exe_bytes "$exe_bytes"
check bundle_kb "$bundle_kb"

# Parts recorded before this check existed have no baseline; say so quietly.
check_part() {
    local name=$1 now=$2 was
    was=$(awk -v k="$name" '$1 == k {print $2}' "$BASELINE")
    if [[ ! "$was" =~ ^[0-9]+$ ]]; then
        echo "size-watch: $name $now (not in the baseline yet)"
        return
    fi
    local delta=$(( now - was ))
    echo "size-watch: $name $was → $now ($( (( delta >= 0 )) && echo +)$delta B)"
    if (( delta > PART_LIMIT_BYTES )); then
        echo "size-watch: WARNING $name grew more than $(( PART_LIMIT_BYTES / 1024 )) KB"
        warned=1
    fi
}
for p in "${parts[@]}"; do check_part $p; done

for f in $frameworks; do
    if ! grep -qx "link $f" "$BASELINE"; then
        echo "size-watch: WARNING new linked library $f"
        warned=1
    fi
done

if (( warned )); then
    echo "size-watch: if the growth is intended, accept it with --update and commit the baseline"
fi
