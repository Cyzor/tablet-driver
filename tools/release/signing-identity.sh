#!/usr/bin/env bash
# Prints the SHA-1 of the Developer ID Application certificate to sign with:
# of the valid ones for this team in the keychain, the last to expire. After a
# renewal two share one name, and codesign refuses a name that matches both.
#
# Warns when none lasts another 60 days. To renew, choose Developer ID
# Application on Apple's site, then the newest Sub-CA: a certificate can't
# outlive the authority that issues it.
#
# Usage: tools/release/signing-identity.sh

set -euo pipefail
cd "$(dirname "$0")/../.."

TEAM=$(sed -n 's/^MOCKTAB_TEAM = *//p' Config/Identity.xcconfig)
valid=$(security find-identity -v -p codesigning \
    | sed -n "s/.* \([0-9A-F]\{40\}\) \"Developer ID Application: .*($TEAM)\"/\1/p" | sort -u)
[[ -n "$valid" ]] || { echo "error: no valid Developer ID Application certificate for team $TEAM" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
security find-certificate -a -Z -p -c "Developer ID Application" | awk -v dir="$work/" '
    /^SHA-1 hash: / { file = dir $3; next }
    /BEGIN CERTIFICATE/ { on = 1 }
    on { print > file }
    /END CERTIFICATE/ { on = 0; close(file) }'

best="" best_ends=0
for hash in $valid; do
    ends=$(LC_ALL=C date -j -u -f "%b %e %T %Y GMT" \
        "$(openssl x509 -in "$work/$hash" -noout -enddate | sed 's/^notAfter=//')" +%s)
    if (( ends > best_ends )); then best=$hash best_ends=$ends; fi
done
days=$(( (best_ends - $(date +%s)) / 86400 ))
(( days >= 60 )) || echo "warning: the signing certificate expires in $days days; renew it" >&2
echo "$best"
