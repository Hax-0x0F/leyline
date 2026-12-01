# /// script
# requires-python = ">=3.12"
# dependencies = ["jsonschema[format]==4.25.1", "pyyaml==6.0.3"]
# ///
"""Check schema v0: every valid example passes, every invalid one is rejected."""

import ipaddress
import json
import sys
from pathlib import Path

import yaml
from jsonschema import Draft202012Validator, FormatChecker

ROOT = Path(__file__).resolve().parent.parent / "schema" / "v0"


def load(path: Path):
    text = path.read_text(encoding="utf-8")
    if path.suffix == ".md":
        if not text.startswith("---\n") or "\n---\n" not in text[4:]:
            raise ValueError("no front matter")
        text = text[4:].split("\n---\n", 1)[0]
    return yaml.safe_load(text)


def semantic_errors(obj) -> list[str]:
    """Rules that JSON Schema cannot express for one object."""
    errors = []
    if obj["kind"] == "resource":
        ids = [access["id"] for access in obj.get("access", [])]
        if len(ids) != len(set(ids)):
            errors.append("access ids are not unique")
        if set(obj.get("facts", {})) & set(obj.get("intended", {})):
            errors.append("a name is in both facts and intended")
    if obj["kind"] == "network":
        try:
            ipaddress.ip_network(obj["cidr"])
        except ValueError as error:
            errors.append(str(error))
    return errors


def main() -> int:
    schema = json.loads((ROOT / "leyline.schema.json").read_text(encoding="utf-8"))
    Draft202012Validator.check_schema(schema)
    validator = Draft202012Validator(schema, format_checker=FormatChecker())
    failed = 0
    for expected in ("valid", "invalid"):
        paths = sorted(p for p in (ROOT / "examples" / expected).iterdir() if p.suffix in {".yml", ".md"})
        if not paths:
            print(f"FAIL no {expected} examples")
            failed += 1
        for path in paths:
            # A file that cannot be parsed is always a failure: an invalid
            # example must be rejected by a rule, not by a typo.
            try:
                obj = load(path)
            except (ValueError, yaml.YAMLError) as error:
                print(f"FAIL {expected}/{path.name}: cannot parse: {error}")
                failed += 1
                continue
            errors = [error.message for error in validator.iter_errors(obj)] or semantic_errors(obj)
            ok = bool(errors) == (expected == "invalid")
            failed += not ok
            print(f"{'ok  ' if ok else 'FAIL'} {expected}/{path.name}")
            if not ok:
                print("     " + ("; ".join(errors) or "accepted, but must be rejected")[:400])
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
