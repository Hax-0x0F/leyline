# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Test the email, IPv4 and MAC rules of check_repo.py."""

import sys
import unittest

sys.dont_write_bytecode = True
from check_repo import line_problems  # noqa: E402 - bytecode must be off first

PROBLEM = "IPv4 address outside the documentation ranges"
# Joined here, so that the repo check does not find them in this file.
ADDRESS = ".".join(["10", "20", "30", "40"])
VERSION = ".".join(["1", "8", "1", "3"])


class VendoredTest(unittest.TestCase):
    def test_only_the_email_rule_is_left_out(self):
        email = "someone" + "@" + "mail.test"
        self.assertEqual(line_problems(email), ["email address outside the example domains"])
        self.assertEqual(line_problems(email, vendored=True), [])
        self.assertEqual(line_problems(f"address={ADDRESS}", vendored=True), [PROBLEM])


class IPv4Test(unittest.TestCase):
    def test_versions_are_not_addresses(self):
        for line in (
            f"socat={VERSION}-r0",
            f"PACKAGES=(first=1.0-r0 socat={VERSION}-r12 last=2.0-r1)",
            f'"socat={VERSION}-r0"',
            f"shellcheck-py=={VERSION}",
        ):
            with self.subTest(line):
                self.assertEqual(line_problems(line), [])

    def test_addresses_are_found(self):
        for line in (
            ADDRESS,
            f"address={ADDRESS}",
            f"address={ADDRESS}/24",
            f"{ADDRESS}-r0",
            f"={ADDRESS}-r0",
            f"HOST={ADDRESS}-r0",
            f"address={ADDRESS}-r",
            f"address={ADDRESS}-router",
            f"address={ADDRESS}-r0.example.com",
            f"address={ADDRESS}-r0-old",
            f"address: {ADDRESS}-r0",
            f"http://{ADDRESS}:8080/",
        ):
            with self.subTest(line):
                self.assertEqual(line_problems(line), [PROBLEM])

    def test_a_pin_does_not_hide_an_address(self):
        for line in (f"socat={VERSION}-r0 {ADDRESS}", f"{ADDRESS} socat={VERSION}-r0", f"socat={VERSION}-r0,{ADDRESS}"):
            with self.subTest(line):
                self.assertEqual(line_problems(line), [PROBLEM])

    def test_documentation_addresses_are_allowed(self):
        self.assertEqual(line_problems("address=192.0.2.1 198.51.100.1 203.0.113.1"), [])


MAC_PROBLEM = "MAC address outside the documentation range"
# Built from parts, so that the repo check does not find them in this file.
REAL_MAC = ":".join(["0a", "1b", "2c", "3d", "4e", "5f"])


class MacTest(unittest.TestCase):
    def test_a_mac_is_found(self):
        for line in (REAL_MAC, REAL_MAC.replace(":", "-"), f"mac={REAL_MAC}", f"({REAL_MAC})"):
            with self.subTest(line):
                self.assertEqual(line_problems(line), [MAC_PROBLEM])

    def test_time_ranges_are_not_a_mac(self):
        for line in ("14:33:20-14:33:50", "from 14:33:20-14:33:50 on", "14:33:20:14:33:50", "14-33-20-14-33-50"):
            with self.subTest(line):
                self.assertEqual(line_problems(line), [])

    def test_mixed_separators_are_not_a_mac(self):
        for line in ("0a:1b-2c:3d-4e:5f", "0a-1b:2c:3d:4e:5f"):
            with self.subTest(line):
                self.assertEqual(line_problems(line), [])

    def test_the_documentation_range_is_allowed(self):
        self.assertEqual(line_problems("00:00:5e:00:53:01 00-00-5E-00-53-ff"), [])


if __name__ == "__main__":
    unittest.main()
