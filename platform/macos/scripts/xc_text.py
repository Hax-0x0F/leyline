#!/usr/bin/env python3
"""Prints an interface string of the macOS shell in one language.

    xc_text.py <en|pl> <English key> [argument ...]
    xc_text.py <en|pl> <English key> --prefix

The loop tests (ui-delete.sh, ui-objects.sh) match the app's alert titles
and texts, which are localized. They name each string by its English key
and take the text in the language the app runs in from the string
catalogs in Sources/Leyline/Resources, so the matching cannot drift from
the catalogs. Objects.xcstrings is searched first, because the notes and the
single-file catalogs have keys of their own with the same English text.
With --prefix the text before its first %@ or %lld is printed, without the
space before it. Each %@, %lld or %d in the text is replaced by the next
argument, in order. A key that no catalog holds is an error: the test then
stops instead of matching nothing.
"""

import glob
import json
import os
import re
import sys


def main() -> int:
    if len(sys.argv) < 3 or sys.argv[1] not in ("en", "pl"):
        print("usage: xc_text.py <en|pl> <English key> [argument ...]", file=sys.stderr)
        return 2
    lang, key, args = sys.argv[1], sys.argv[2], sys.argv[3:]
    here = os.path.dirname(os.path.abspath(__file__))
    catalogs = glob.glob(os.path.join(here, "..", "Sources", "Leyline", "Resources", "*.xcstrings"))
    text = None
    catalogs.sort(key=lambda path: (os.path.basename(path) != "Objects.xcstrings", path))
    for path in catalogs:
        with open(path, encoding="utf-8") as f:
            entry = json.load(f)["strings"].get(key)
        if entry is None:
            continue
        unit = entry.get("localizations", {}).get(lang, {}).get("stringUnit")
        text = unit["value"] if unit else key
        break
    if text is None:
        print(f"xc_text.py: no catalog has the key {key!r}", file=sys.stderr)
        return 1
    placeholder = r"%(?:\d+\$)?(?:@|lld|d)"
    if args == ["--prefix"]:
        print(re.split(placeholder, text, maxsplit=1)[0].rstrip(), end="")
        return 0
    it = iter(args)
    print(re.sub(placeholder, lambda _m: next(it, ""), text), end="")
    return 0


sys.exit(main())
