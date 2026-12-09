#!/usr/bin/env python3
"""Git merge driver for String Catalogs (.xcstrings): a three-way merge by string key.

  git config merge.xcstrings.driver "python3 -I .baseline/xcstrings_merge.py %O %A %B %P"
  .gitattributes: *.xcstrings merge=xcstrings

A key changed on one side takes that side. Keys that differ only in their comment get both comments.
A key that both sides changed differently stays as ours and is reported; the merge then stops as a
conflict, so a person picks the translation.
"""
import json
import sys


def load(path):
    with open(path, encoding="utf-8") as f:
        text = f.read()
    return json.loads(text) if text.strip() else {}, text


def without_comment(entry):
    return {k: v for k, v in entry.items() if k != "comment"} if isinstance(entry, dict) else entry


def joined_comments(a, b):
    lines = []
    for c in (a.get("comment", ""), b.get("comment", "")):
        lines += [line for line in c.split("\n") if line and line not in lines]
    out = dict(a)
    out["comment"] = "\n".join(lines)
    return out


def three_way(base, ours, theirs, conflicts, key):
    if ours == theirs:
        return ours
    if ours == base:
        return theirs
    if theirs == base:
        return ours
    if ours is not None and theirs is not None and without_comment(ours) == without_comment(theirs):
        return joined_comments(ours, theirs)
    conflicts.append(key)
    return ours


MISSING = None


def merge(base, ours, theirs):
    conflicts = []
    out = {}
    for field in dict.fromkeys([*ours, *theirs]):
        if field == "strings":
            continue
        out[field] = three_way(base.get(field), ours.get(field), theirs.get(field), conflicts, field)
    b, o, t = base.get("strings", {}), ours.get("strings", {}), theirs.get("strings", {})
    strings = {}
    for key in sorted(set(o) | set(t)):
        value = three_way(b.get(key, MISSING), o.get(key, MISSING), t.get(key, MISSING), conflicts, key)
        if value is not MISSING:
            strings[key] = value
    out["strings"] = strings
    if "version" in out:
        out["version"] = out.pop("version")  # Xcode writes it last
    return {k: v for k, v in out.items() if v is not None}, conflicts


def main(argv):
    if len(argv) < 3:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    base_path, ours_path, theirs_path = argv[:3]
    name = argv[3] if len(argv) > 3 else ours_path
    try:
        base, _ = load(base_path)
        ours, ours_text = load(ours_path)
        theirs, _ = load(theirs_path)
    except ValueError as e:
        print(f"{name}: not valid JSON ({e}); merge it by hand", file=sys.stderr)
        return 1
    merged, conflicts = merge(base, ours, theirs)
    sep = " : " if '" : ' in ours_text else ": "
    with open(ours_path, "w", encoding="utf-8") as f:
        f.write(json.dumps(merged, indent=2, ensure_ascii=False, separators=(",", sep)) + "\n")
    for key in conflicts:
        print(f"{name}: both sides changed '{key}'; ours was kept, pick the translation by hand", file=sys.stderr)
    return 1 if conflicts else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
