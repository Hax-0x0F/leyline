# /// script
# requires-python = ">=3.12"
# dependencies = ["jsonschema[format]==4.25.1", "pyyaml==6.0.3"]
# ///
"""Test that validate_schema.py reads YAML like the core.

The cases follow the tests in core/crates/leyline-core/src/yaml.rs and
markdown.rs. Keep the two in step.
"""

import sys
import unittest

sys.dont_write_bytecode = True
import yaml  # noqa: E402
from validate_schema import Refused, _core_float, front_matter, load_yaml  # noqa: E402 - bytecode must be off first


def code(text: str) -> str:
    try:
        load_yaml(text)
    except Refused as error:
        return error.code
    except yaml.YAMLError:
        return "yaml-syntax"
    raise AssertionError(f"accepted: {text!r}")


class CoreSchemaTest(unittest.TestCase):
    def test_core_schema_scalars(self):
        text = (
            'a: 10\nb: "10"\nc: 7.24.7\nd: 7.5\ne: true\nf: yes\ng: ~\nh: 2001:db8::10\n'
            "i: 0x1f\nj: 2026-12-01\nk: -3\nl: 1e3\n"
        )
        self.assertEqual(
            load_yaml(text),
            {
                "a": 10,
                "b": "10",
                "c": "7.24.7",
                "d": 7.5,
                "e": True,
                "f": "yes",
                "g": None,
                "h": "2001:db8::10",
                "i": 31,
                "j": "2026-12-01",
                "k": -3,
                "l": 1000.0,
            },
        )

    def test_yaml_1_1_values_are_text(self):
        text = "a: on\nb: NO\nc: 1:20\nd: 2026-12-01 10:00:00\ne: 0b101\nf: 1_000\ng: y\n"
        self.assertEqual(
            load_yaml(text),
            {"a": "on", "b": "NO", "c": "1:20", "d": "2026-12-01 10:00:00", "e": "0b101", "f": "1_000", "g": "y"},
        )

    def test_quoted_and_block_scalars_are_text(self):
        text = "a: 'true'\nb: |\n  10\nc: \"\"\nd:\n"
        self.assertEqual(load_yaml(text), {"a": "true", "b": "10\n", "c": "", "d": None})

    def test_numbers(self):
        text = "a: 0o17\nb: +5\nc: 007\nd: .5\ne: 1.\n"
        self.assertEqual(load_yaml(text), {"a": 15, "b": 5, "c": 7, "d": 0.5, "e": 1.0})
        self.assertEqual(load_yaml("a: -0x1f\nb: 0X1F\n"), {"a": "-0x1f", "b": "0X1F"})

    def test_floats(self):
        for ok in ["1.5", ".5", "1.", "1e5", "1.5E-3"]:
            self.assertTrue(_core_float(ok), ok)
        for bad in ["1.2.3", "e5", ".", "1e", "1.5e+", "abc"]:
            self.assertFalse(_core_float(bad), bad)


class RefusedTest(unittest.TestCase):
    def test_refuses_hostile_and_ambiguous_yaml(self):
        cases = {
            "a: &x 1\nb: *x\n": "yaml-alias",
            "a: !!binary aGk=\n": "yaml-tag",
            "a: !local x\n": "yaml-tag",
            "a: 1\na: 2\n": "yaml-duplicate-key",
            "a: 1\n'a': 2\n": "yaml-duplicate-key",
            "a: 1\n---\nb: 2\n": "yaml-multiple-documents",
            "? [a]\n: 1\n": "yaml-unsupported-value",
            "a: .inf\n": "yaml-unsupported-value",
            "a: 99999999999999999999999\n": "yaml-unsupported-value",
            "a: 1e999\n": "yaml-unsupported-value",
            "a: [1, 2\n": "yaml-syntax",
            "": "yaml-empty",
            "# only a comment\n": "yaml-empty",
        }
        for text, expected in cases.items():
            self.assertEqual(code(text), expected, text)

    def test_limits_depth_and_size(self):
        self.assertEqual(code("[" * 100 + "]" * 100), "yaml-too-deep")
        self.assertEqual(code("[" + ", ".join(["1"] * 50_001) + "]"), "yaml-too-many-nodes")


class FrontMatterTest(unittest.TestCase):
    def test_splits_front_matter(self):
        self.assertEqual(front_matter("---\na: 1\n---\n\n# Title\n"), "a: 1\n")
        self.assertEqual(front_matter("---\r\na: 1\r\n---\r\nx"), "a: 1\r\n")
        for text in ["# No front matter\n", "---\na: 1\n", "---"]:
            with self.assertRaises(Refused, msg=text):
                front_matter(text)

    def test_empty_front_matter_is_refused(self):
        self.assertEqual(code(front_matter("---\n---\n# Title\n")), "yaml-empty")


if __name__ == "__main__":
    unittest.main()
