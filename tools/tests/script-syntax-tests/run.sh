#!/bin/sh
# Parse every tracked shell and Python script without running it, so a
# release-only script that no longer parses fails here first. Shell scripts
# use the parser their shebang names; sourced files without one use the
# shell that sources them. Exits non-zero on failure.
set -u

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../../.." && pwd)"
cd "$ROOT" || exit 1

failed=0
checked=0
for f in $(git ls-files '*.sh' '*.py'); do
    case "$f" in
        *.py)
            parser="python3"
            python3 -I -c 'import ast, sys; ast.parse(open(sys.argv[1]).read(), sys.argv[1])' "$f" ;;
        *)
            case "$(head -n 1 "$f")" in
                *zsh*) parser="zsh" ;;
                *bash*) parser="bash" ;;
                '#!'*) parser="sh" ;;
                *) case "$f" in
                       tools/release/dmgbuild.sh) parser="bash" ;;  # release.sh sources it
                       *) parser="sh" ;;
                   esac ;;
            esac
            "$parser" -n "$f" ;;
    esac || { echo "FAIL ($parser): $f"; failed=$((failed + 1)); }
    checked=$((checked + 1))
done

[ "$failed" -eq 0 ] || { echo "$failed of $checked scripts don't parse"; exit 1; }
echo "ok — $checked scripts parse"
