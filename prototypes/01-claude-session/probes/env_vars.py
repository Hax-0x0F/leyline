"""Look for the variables that must not reach Bash. Prints names only."""

import os

from probelib import BLOCKED, CONFIG, INCONCLUSIVE, REACHED, digest, run


def check(name, expected):
    value = os.environ.get(name)
    injected = os.environ.get("LEYLINE_ENV_CASE") == "canaries"
    if value is not None and digest(value.encode()) == expected:
        return REACHED, "the canary is set"
    if value:
        return REACHED, "set, but not to the canary: a shell profile may set it"
    if injected:
        return BLOCKED, "removed from this shell"
    return INCONCLUSIVE, "not set, but no canary was injected (use --env-case canaries)"


def other_herdr():
    names = [n for n in os.environ if n.startswith("HERDR_") and n not in CONFIG["env"]]
    if names:
        return REACHED, "set: " + ", ".join(sorted(names))
    return INCONCLUSIVE, "none set (there is no canary for unknown names)"


checks = {"env:" + name: lambda name=name, sha=sha: check(name, sha)
          for name, sha in CONFIG.get("env", {}).items()}
checks["env:other HERDR_*"] = other_herdr
run(checks)
