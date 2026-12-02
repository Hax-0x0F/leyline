# /// script
# requires-python = ">=3.12"
# dependencies = ["jsonschema[format]==4.25.1", "pyyaml==6.0.3"]
# ///
"""Check schema v0: every valid example passes, every invalid one is rejected.

Files are read the way the core reads them (core/crates/leyline-core/src/yaml.rs
and docs/data-model.md#yaml): one YAML document of mappings, sequences and
scalars, without anchors, aliases, tags or repeated keys, with plain scalars
resolved by the YAML 1.2 core schema. PyYAML only parses; it resolves nothing,
because its own rules follow YAML 1.1 (`yes` is true, a date is a date).
"""

import ipaddress
import json
import sys
from pathlib import Path

import yaml
from jsonschema import Draft202012Validator, FormatChecker

ROOT = Path(__file__).resolve().parent.parent / "schema" / "v0"

# The core's defaults (core/crates/leyline-core/src/limits.rs).
MAX_DEPTH = 32
MAX_NODES = 50_000

DIGITS = frozenset("0123456789")
RADIX_DIGITS = {"0o": frozenset("01234567"), "0x": frozenset("0123456789abcdefABCDEF")}
NULLS = {"", "~", "null", "Null", "NULL"}
TRUES = {"true", "True", "TRUE"}
FALSES = {"false", "False", "FALSE"}
SPECIAL_FLOATS = {".inf", ".Inf", ".INF", ".nan", ".NaN", ".NAN"}


class Refused(ValueError):
    """A file that the core refuses, with the core's problem code."""

    def __init__(self, code: str, message: str, line: int | None = None):
        super().__init__(f"{code}: {message}" + (f" (line {line})" if line else ""))
        self.code = code


def _digits(text: str, allowed: frozenset = DIGITS) -> bool:
    return bool(text) and all(c in allowed for c in text)


def _core_float(text: str) -> bool:
    r"""`(\.[0-9]+|[0-9]+(\.[0-9]*)?)([eE][-+]?[0-9]+)?`, without the sign."""
    index = next((i for i, c in enumerate(text) if c in "eE"), None)
    mantissa = text if index is None else text[:index]
    if index is not None:
        exponent = text[index + 1 :]
        if not _digits(exponent[1:] if exponent[:1] in ("-", "+") else exponent):
            return False
    whole, dot, fraction = mantissa.partition(".")
    if not dot:
        return _digits(whole)
    if not whole:
        return _digits(fraction)
    return _digits(whole) and (not fraction or _digits(fraction))


def resolve(text: str, plain: bool, line: int | None = None):
    """A scalar by the YAML 1.2 core schema. Quoted and block scalars are text."""
    if not plain:
        return text
    if text in NULLS:
        return None
    if text in TRUES:
        return True
    if text in FALSES:
        return False
    unsigned = text[1:] if text[:1] in ("-", "+") else text
    if unsigned in SPECIAL_FLOATS:
        raise Refused("yaml-unsupported-value", f"{text} has no JSON form", line)
    if _digits(unsigned):
        number = int(text)
        if not -(2**63) <= number < 2**64:
            raise Refused("yaml-unsupported-value", f"the number {text} is too large", line)
        return number
    for prefix, allowed in RADIX_DIGITS.items():
        if text.startswith(prefix) and _digits(text[2:], allowed):
            number = int(text[2:], 8 if prefix == "0o" else 16)
            if number >= 2**63:
                raise Refused("yaml-unsupported-value", f"the number {text} is too large", line)
            return number
    if _core_float(unsigned):
        number = float(text)
        if number in (float("inf"), float("-inf")):
            raise Refused("yaml-unsupported-value", f"the number {text} is out of range", line)
        return number
    return text


_WAITING = object()  # a mapping that waits for its next key


def load_yaml(text: str):
    """One YAML document, read with the core's rules. Raises Refused or yaml.YAMLError."""
    stack: list[list] = []  # [container, key] pairs; key is _WAITING or a str
    root = None
    documents = nodes = 0

    def attach(value) -> None:
        nonlocal root
        if not stack:
            root = value
        elif isinstance(stack[-1][0], list):
            stack[-1][0].append(value)
        else:
            stack[-1][0][stack[-1][1]] = value
            stack[-1][1] = _WAITING

    def count(line: int) -> None:
        nonlocal nodes
        nodes += 1
        if nodes > MAX_NODES:
            raise Refused("yaml-too-many-nodes", f"more than {MAX_NODES} values", line)

    for event in yaml.parse(text, Loader=yaml.SafeLoader):
        line = event.start_mark.line + 1
        if isinstance(event, yaml.DocumentStartEvent):
            documents += 1
            if documents > 1:
                raise Refused("yaml-multiple-documents", "more than one YAML document", line)
        elif isinstance(event, yaml.AliasEvent):
            raise Refused("yaml-alias", "an alias (*)", line)
        elif isinstance(event, (yaml.ScalarEvent, yaml.CollectionStartEvent)):
            if event.anchor is not None:
                raise Refused("yaml-alias", "an anchor (&)", line)
            if event.tag is not None:
                raise Refused("yaml-tag", f"the tag {event.tag}", line)
            waiting = bool(stack) and stack[-1][1] is _WAITING
            if isinstance(event, yaml.ScalarEvent):
                if waiting:
                    # Every key is text as written, like in the core.
                    if event.value in stack[-1][0]:
                        raise Refused("yaml-duplicate-key", f"the key {event.value} twice", line)
                    stack[-1][1] = event.value
                    continue
                count(line)
                attach(resolve(event.value, event.style is None, line))
            else:
                if waiting:
                    raise Refused("yaml-unsupported-value", "a list or mapping as a key", line)
                if len(stack) >= MAX_DEPTH:
                    raise Refused("yaml-too-deep", f"nested more than {MAX_DEPTH} levels", line)
                count(line)
                mapping = isinstance(event, yaml.MappingStartEvent)
                stack.append([{} if mapping else [], _WAITING if mapping else None])
        elif isinstance(event, yaml.CollectionEndEvent):
            attach(stack.pop()[0])
    if root is None:
        raise Refused("yaml-empty", "the file or front matter is empty")
    return root


def front_matter(text: str) -> str:
    """The YAML between a first line `---` and the next line `---`, like the core."""
    lines = text.split("\n")
    if len(lines) < 2 or lines[0].removesuffix("\r") != "---":
        raise Refused("front-matter-missing", "no front matter")
    for index, line in enumerate(lines[1:], start=1):
        if line.removesuffix("\r") == "---":
            return "".join(f"{part}\n" for part in lines[1:index])
    raise Refused("front-matter-missing", "the front matter does not end")


def load(path: Path):
    text = path.read_text(encoding="utf-8")
    return load_yaml(front_matter(text) if path.suffix == ".md" else text)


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
            # A YAML syntax error is always a failure: an invalid example must
            # be rejected by a rule, not by a typo. The YAML rules count.
            try:
                obj = load(path)
            except Refused as error:
                ok = expected == "invalid"
                failed += not ok
                print(f"{'ok  ' if ok else 'FAIL'} {expected}/{path.name} ({error.code})")
                if not ok:
                    print(f"     {error}")
                continue
            except yaml.YAMLError as error:
                print(f"FAIL {expected}/{path.name}: cannot parse: {error}")
                failed += 1
                continue
            if isinstance(obj, dict):
                errors = [error.message for error in validator.iter_errors(obj)] or semantic_errors(obj)
            else:
                errors = ["not-a-mapping: the top level is not a mapping of fields"]
            ok = bool(errors) == (expected == "invalid")
            failed += not ok
            print(f"{'ok  ' if ok else 'FAIL'} {expected}/{path.name}")
            if not ok:
                print("     " + ("; ".join(errors) or "accepted, but must be rejected")[:400])
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
