"""Writes results.md for prototype 6 from one run's folder. Standard library only."""

import datetime
import json
import platform
import re
import subprocess
import sys

KEEP = (
    "WITH_APPLE_VIDEOTOOLBOX",
    "WITH_FFMPEG",
    "WITH_FFMPEG_HWACCEL",
    "WITH_GFX_H264",
    "WITH_OPENH264",
    "WITH_KRB5",
    "WITH_FUSE",
    "WITH_CLIPRDR_FILE_APPLE",
    "WITH_CLIENT_SDL3",
    "WITH_CLIENT_MAC",
    "WITH_OPENSSL",
    "WITH_PCSC",
    "WITH_SERVER",
    "WITH_VERBOSE_WINPR_ASSERT",
)


def tool(*args):
    try:
        out = subprocess.run(args, capture_output=True, text=True, check=False)
        return (out.stdout or out.stderr).strip().splitlines()[0]
    except OSError:
        return "not found"


def main():
    run = sys.argv[1]
    with open(f"{run}/results.jsonl") as f:
        rows = [json.loads(line) for line in f if line.strip()]
    with open(f"{run}/freerdp.txt") as f:
        lines = f.read().splitlines()
    library = next((x for x in lines if x.startswith("library:")), "library: ?")
    config = next((x for x in lines if x.startswith("Build configuration:")), "")
    options = dict(re.findall(r"(WITH_[A-Z0-9_]+)=(\S*)", config))
    kept = ", ".join(f"{k}={options.get(k, '?')}" for k in KEEP)
    counts = {}
    for r in rows:
        counts[r["result"]] = counts.get(r["result"], 0) + 1
    mac = platform.mac_ver()[0]
    build = tool("sw_vers", "-buildVersion")
    print("# Results of prototype 6 on macOS")
    print()
    print(
        f"Run on {datetime.date.today().isoformat()}, macOS {mac} ({build}), "
        f"{platform.machine()}, FreeRDP {library.split()[-1]} from Homebrew, "
        f"{tool('rustc', '--version')}, {tool('swift', '--version')}."
    )
    print("Written by `run.sh --update`. The meaning of each result is in README.md.")
    print("The live run at the end is filled in by hand: copy it back after a new run.")
    print()
    print(f"FreeRDP build options that matter here: {kept}.")
    print()
    print(", ".join(f"{n} {k}" for k, n in sorted(counts.items())) + ".")
    print()
    print("| Id | Area | Test | Result | What happened |")
    print("|---|---|---|---|---|")
    for r in rows:
        detail = r["detail"].replace("|", "\\|")
        print(f"| {r['id']} | {r['area']} | {r['test']} | {r['result']} | {detail} |")
    print()
    print("## Live run")
    print()
    print("Not run yet. The coordinator runs it outside herdr against the lab server:")
    print()
    print("```sh")
    print("./run.sh live --host <host> --user <user>                        # first use")
    print("./run.sh live --host <host> --user <user> --fingerprint <sha256> # session")
    print("```")
    print()
    print("Record the date, the server, the output, and the logon attempts that")
    print("the server counted (Security log events 4624 and 4625).")


if __name__ == "__main__":
    main()
