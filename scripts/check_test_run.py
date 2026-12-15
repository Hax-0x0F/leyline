# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Run a test command and fail when its run ended without saying so.

A test that ends the process with exit code 0 (`NSApp.terminate`, `exit(0)`,
a stopped main run loop) makes the rest of the run vanish: the tests after
it never start, and the command still reports success. This runs the
command, shows its output as it comes, and then checks that the output
tells the whole story:

    check_test_run.py swift <package folder>
        `swift test list` counts the tests; `swift test` runs them. Every
        "Test run started." needs its "Test run with N tests" line, and the
        tests that ran (Swift Testing and XCTest) must be as many as listed.
    check_test_run.py cargo <folder> <cargo test arguments...>
        Every test binary and doctest run that cargo starts ("Running",
        "Doc-tests") needs its "test result:" line.

The exit code of the command comes first: a failing run fails as it is.
The checks are in `swift_problems` and `cargo_problems`, which return what
is wrong, so `test_check_test_run.py` can try them on text.
"""

import re
import subprocess
import sys

SWIFT_STARTED = re.compile(r"^◇ Test run started\.", re.M)
SWIFT_SUMMARY = re.compile(r"^[✔✘] Test run with (\d+) tests? ", re.M)
# XCTest prints the count of a bundle on the line after its "All tests" suite.
XCTEST_ALL = re.compile(r"Test Suite 'All tests' (?:passed|failed) at [^\n]*\n\s*Executed (\d+) tests?,")
CARGO_STARTED = re.compile(r"^\s+(?:Running|Doc-tests) ", re.M)
CARGO_RESULT = re.compile(r"^test result: ", re.M)


def swift_problems(listed: int, output: str) -> list[str]:
    """What is wrong with the output of a `swift test` that exited with 0."""
    problems = []
    started = len(SWIFT_STARTED.findall(output))
    summaries = [int(n) for n in SWIFT_SUMMARY.findall(output)]
    if started != len(summaries):
        problems.append(
            f"{started} test runs started but {len(summaries)} printed their summary: "
            "the process ended in the middle of a run"
        )
    ran = sum(summaries) + sum(int(n) for n in XCTEST_ALL.findall(output))
    if ran != listed:
        problems.append(f"`swift test list` has {listed} tests but the runs report {ran}")
    if listed == 0:
        problems.append("`swift test list` found no tests, so nothing was checked")
    return problems


def cargo_problems(output: str) -> list[str]:
    """What is wrong with the output of a `cargo test` that exited with 0."""
    started = len(CARGO_STARTED.findall(output))
    results = len(CARGO_RESULT.findall(output))
    problems = []
    if started != results:
        problems.append(
            f"cargo started {started} test runs but {results} printed 'test result:': "
            "a test binary ended in the middle of its run"
        )
    if started == 0:
        problems.append("cargo ran no tests, so nothing was checked")
    return problems


def run(command: list[str], cwd: str) -> tuple[int, str]:
    """Runs `command`, echoes its output as it comes, returns the status and the text."""
    lines = []
    with subprocess.Popen(
        command, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace"
    ) as process:
        for line in process.stdout or []:
            sys.stdout.write(line)
            sys.stdout.flush()
            lines.append(line)
    return process.returncode, "".join(lines)


def fail(problems: list[str]) -> int:
    """Prints the problems and returns the exit code: 1 if there are any, else 0."""
    for problem in problems:
        print(f"check_test_run: {problem}", file=sys.stderr)
    return 1 if problems else 0


def main(argv: list[str]) -> int:
    if len(argv) >= 3 and argv[1] == "swift":
        folder = argv[2]
        listing = subprocess.run(["swift", "test", "list"], cwd=folder, capture_output=True, text=True, check=False)
        if listing.returncode != 0:
            sys.stderr.write(listing.stderr)
            return fail(["`swift test list` failed"])
        listed = len([line for line in listing.stdout.splitlines() if line.strip()])
        status, output = run(["swift", "test"], folder)
        if status != 0:
            return status
        return fail(swift_problems(listed, output))
    if len(argv) >= 4 and argv[1] == "cargo":
        status, output = run(["cargo", "test", *argv[3:]], argv[2])
        if status != 0:
            return status
        return fail(cargo_problems(output))
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
