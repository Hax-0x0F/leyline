# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Test check_test_run.py on the shapes of `swift test` and `cargo test` output."""

import importlib.util
import sys
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("check_test_run", Path(__file__).with_name("check_test_run.py"))
if spec is None or spec.loader is None:
    raise SystemExit("cannot load check_test_run.py")
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)

XCTEST_EMPTY = (
    "Test Suite 'All tests' started at 2026-12-15 07:52:50.230.\n"
    "Test Suite 'All tests' passed at 2026-12-15 07:52:50.231.\n"
    "\t Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.001) seconds\n"
)


def swift_run(*counts: int) -> str:
    """One `swift test` output: the empty XCTest pass, then a Swift Testing run for each count."""
    text = XCTEST_EMPTY
    for count in counts:
        text += (
            "◇ Test run started.\n"
            f"✔ Test aTest() passed after 0.001 seconds.\n"
            f"✔ Test run with {count} test{'' if count == 1 else 's'} in 3 suites passed after 1.5 seconds.\n"
        )
    return text


class SwiftTest(unittest.TestCase):
    def test_a_whole_run_passes(self):
        self.assertEqual(guard.swift_problems(257 + 74 + 13 + 366, swift_run(13, 74, 257, 366)), [])

    def test_one_test_is_called_a_test(self):
        self.assertEqual(guard.swift_problems(1, swift_run(1)), [])

    def test_a_failed_run_still_counts_as_a_whole_one(self):
        text = swift_run(2).replace("✔ Test run with", "✘ Test run with")
        self.assertEqual(guard.swift_problems(2, text), [])

    def test_a_run_that_stops_without_its_summary_is_found(self):
        text = swift_run(13, 74) + "◇ Test run started.\n◇ Test aTest() started.\n"
        problems = guard.swift_problems(13 + 74 + 366, text)
        self.assertEqual(len(problems), 2)
        self.assertIn("ended in the middle of a run", problems[0])
        self.assertIn("has 453 tests but the runs report 87", problems[1])

    def test_fewer_tests_than_listed_are_found_although_every_run_ends(self):
        problems = guard.swift_problems(10, swift_run(9))
        self.assertEqual(len(problems), 1)
        self.assertIn("has 10 tests but the runs report 9", problems[0])

    def test_more_tests_than_listed_are_found(self):
        self.assertEqual(len(guard.swift_problems(9, swift_run(10))), 1)

    def test_xctest_tests_count_with_the_swift_testing_ones(self):
        xctest = (
            "Test Suite 'All tests' started at 2026-12-15 07:52:50.230.\n"
            "Test Suite 'All tests' passed at 2026-12-15 07:52:50.231.\n"
            "\t Executed 4 tests, with 0 failures (0 unexpected) in 0.010 (0.011) seconds\n"
        )
        self.assertEqual(guard.swift_problems(4 + 6, xctest + swift_run(6)), [])
        # A suite's own line is not the bundle's: only "All tests" counts.
        suite = "Test Suite 'FooTests' passed at x.\n\t Executed 4 tests, with 0 failures in 0.0 seconds\n"
        self.assertEqual(guard.swift_problems(6, suite + swift_run(6)), [])

    def test_nothing_listed_is_a_problem_even_if_nothing_ran(self):
        self.assertTrue(guard.swift_problems(0, swift_run(0)))
        self.assertTrue(guard.swift_problems(0, ""))


CARGO_OK = """\
     Running unittests src/lib.rs (target/debug/deps/leyline_core-0123)

running 3 tests
test a ... ok

test result: ok. 3 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.00s

     Running tests/git.rs (target/debug/deps/git-4567)

running 1 test
test b ... ok

test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.10s

   Doc-tests leyline_core

running 0 tests

test result: ok. 0 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.00s
"""


class CargoTest(unittest.TestCase):
    def test_every_binary_with_its_result_passes(self):
        self.assertEqual(guard.cargo_problems(CARGO_OK), [])

    def test_a_binary_that_ends_in_the_middle_is_found(self):
        text = CARGO_OK + "     Running tests/more.rs (target/debug/deps/more-89ab)\n\nrunning 5 tests\ntest c ... ok\n"
        problems = guard.cargo_problems(text)
        self.assertEqual(len(problems), 1)
        self.assertIn("started 4 test runs but 3", problems[0])

    def test_no_tests_at_all_is_a_problem(self):
        self.assertTrue(guard.cargo_problems("Finished `test` profile\n"))


class RunTest(unittest.TestCase):
    def test_run_echoes_the_output_and_returns_the_status(self):
        status, output = guard.run([sys.executable, "-c", "print('one'); import sys; sys.exit(3)"], ".")
        self.assertEqual((status, output), (3, "one\n"))


if __name__ == "__main__":
    unittest.main()
