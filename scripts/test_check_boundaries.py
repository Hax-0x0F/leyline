# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Test check_boundaries.py with synthetic `cargo tree` output."""

import sys
import unittest

sys.dont_write_bytecode = True
from check_boundaries import serves_claude, violations  # noqa: E402 - bytecode must be off first


class Boundaries(unittest.TestCase):
    def test_names(self) -> None:
        self.assertTrue(serves_claude("leyline-gateway"))
        self.assertTrue(serves_claude("leyline-hub-mcp"))
        self.assertFalse(serves_claude("leyline-core"))
        self.assertFalse(serves_claude("leyline-ffi"))

    def test_clean_tree(self) -> None:
        tree = "leyline-gateway v0.1.0 (/x)|\nleyline-core v0.1.0 (/y)|\nserde v1.0.229|derive,std\n"
        self.assertEqual(violations("leyline-gateway", tree), [])

    def test_forbidden_crate_directly_or_not(self) -> None:
        for name in ("leyline-sealed", "leyline-vault", "leyline-vault-protocol", "leyline-helpers"):
            tree = f"leyline-gateway v0.1.0 (/x)|\nsomething v1.0.0|\n{name} v0.1.0 (/z)|\n"
            self.assertEqual(len(violations("leyline-gateway", tree)), 1, name)

    def test_core_with_vault(self) -> None:
        tree = "leyline-hub v0.1.0 (/x)|\nleyline-core v0.1.0 (/y)|default,vault\n"
        self.assertEqual(violations("leyline-hub", tree), ["leyline-hub turns on leyline-core's `vault` feature"])
        # A feature whose name only contains the word is not `vault`.
        tree = "leyline-hub v0.1.0 (/x)|\nleyline-core v0.1.0 (/y)|vaultless\n"
        self.assertEqual(violations("leyline-hub", tree), [])


if __name__ == "__main__":
    unittest.main()
