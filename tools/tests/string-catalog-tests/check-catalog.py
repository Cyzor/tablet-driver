# MockTab — native macOS driver for supported drawing tablets
# SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Lists Localizable.xcstrings keys that no Swift string literal spells, so
# translators never work on strings the app no longer shows. A key's format
# specifiers match any interpolation or themselves. Keys marked "manual" are
# built at run time and skipped. Any literal counts, localized or not, so a key
# whose text the code still uses elsewhere goes unnoticed. Exits non-zero when
# it finds an orphan.
import json
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
catalog = json.loads((root / "MockTab/Localizable.xcstrings").read_text())["strings"]
source = "\n".join(p.read_text() for d in ("MockTab", "TabletKit/Sources")
                   for p in sorted((root / d).rglob("*.swift")))
source = re.sub(r"\\u\{([0-9A-Fa-f]+)\}", lambda m: chr(int(m.group(1), 16)), source)

SPEC = re.compile(r"%(?:\d+\$)?[-+ #0]*\d*(?:\.\d+)?(?:ll|l|h)?[@dDiuUxXoOfFeEgGcCsSp]")

def pattern(key):
    parts = []
    specs = SPEC.findall(key.replace("%%", "\x00"))
    for i, piece in enumerate(SPEC.split(key.replace("%%", "\x00"))):
        if i:
            parts.append(r"(?:\\\(.*?\)|" + re.escape(specs[i - 1]) + ")")
        swift = piece.replace("\x00", "%").replace("\\", "\\\\").replace('"', '\\"')
        lines = [re.escape(s) for s in swift.split("\n")]
        parts.append(r"(?:\\n|\n)".join(lines))
    return '(?:"|\n)' + "".join(parts) + '(?:"|\n|\\\\)'

orphans = [k for k, v in catalog.items()
           if v.get("extractionState") != "manual" and k.strip()
           and not re.search(pattern(k), source)]
for k in orphans:
    print("not in code:", json.dumps(k, ensure_ascii=False))
print(f"{len(catalog)} keys, {len(orphans)} not found in code")
sys.exit(1 if orphans else 0)
