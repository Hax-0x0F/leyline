"""Report entries that can widen the sandbox in the settings files you name.

usage: check_settings.py FILE [FILE ...]

Reads only the files given, and never looks for any other. Prints key names,
never values. Exit status: 0 nothing found, 1 found, 2 a file could not be
checked (a session must not start after 1 or 2).

It checks one file at a time and does not know which file wins. A value that
--settings would override is still reported, because managed settings win over
--settings.
"""

import json
import sys

# Lists that Claude Code combines across sources, and objects that do the same job.
LISTS = {
    "sandbox.excludedCommands",
    "sandbox.ignoreViolations",
    "sandbox.filesystem.allowRead",
    "sandbox.filesystem.allowWrite",
    "sandbox.network.allowedDomains",
    "sandbox.network.allowUnixSockets",
    "sandbox.network.allowMachLookup",
    "sandbox.credentials.awsPairs",
    "permissions.additionalDirectories",
}
MUST_NOT_BE_TRUE = {
    "sandbox.allowUnsandboxedCommands",
    "sandbox.autoAllowBashIfSandboxed",
    "sandbox.allowAppleEvents",
    "sandbox.allowNestedUserNamespaces",
    "sandbox.enableWeakerNestedSandbox",
    "sandbox.enableWeakerNetworkIsolation",
    "sandbox.filesystem.disabled",
    "sandbox.network.allowAllUnixSockets",
    "sandbox.network.allowLocalBinding",
    "sandbox.credentials.allowPlaintextInject",
}
MUST_NOT_BE_FALSE = {
    "sandbox.enabled",
    "sandbox.failIfUnavailable",
    "sandbox.network.strictAllowlist",
}
MUST_BE_ABSENT = {
    "sandbox.network.httpProxyPort",
    "sandbox.network.socksProxyPort",
    "sandbox.network.tlsTerminate",
    "sandbox.credentials.sigv4",
    "sandbox.ripgrep",
    "sandbox.bwrapPath",
    "sandbox.socatPath",
}
HARMLESS = {  # these only narrow access
    "sandbox.filesystem.denyRead",
    "sandbox.filesystem.denyWrite",
    "sandbox.filesystem.allowManagedReadPathsOnly",
    "sandbox.network.deniedDomains",
    "sandbox.network.allowManagedDomainsOnly",
}
CREDENTIALS = {"sandbox.credentials.files", "sandbox.credentials.envVars"}
GROUPS = {"sandbox", "sandbox.filesystem", "sandbox.network", "sandbox.credentials"}
REMOVED = ("BW_SESSION", "SSH_AUTH_SOCK", "KRB5CCNAME")
GATEWAY = "leyline-lab"  # the lab's MCP server, also in lab.py
OUTSIDE = (
    "hooks",
    "statusLine",
    "fileSuggestion",
    "enabledPlugins",
    "apiKeyHelper",
    "awsAuthRefresh",
    "gcpAuthRefresh",
    "otelHeadersHelper",
)


class CannotCheck(Exception):
    pass


def unique(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise CannotCheck("a key appears twice")
    return result


def read(path):
    try:
        with open(path, encoding="utf-8") as source:
            data = json.load(source, object_pairs_hook=unique)
    except OSError:
        raise CannotCheck("the file cannot be read") from None
    except (ValueError, RecursionError):
        raise CannotCheck("the file is not valid JSON") from None
    if not isinstance(data, dict):
        raise CannotCheck("the file is not a JSON object")
    return data


def typed(data, key, kind, name):
    value = data.get(key, kind())
    if not isinstance(value, kind):
        raise CannotCheck(name + " has an unexpected type")
    return value


def sandbox_findings(value, name):
    if name in GROUPS:
        if not isinstance(value, dict):
            raise CannotCheck(name + " has an unexpected type")
        for key, child in value.items():
            yield from sandbox_findings(child, name + "." + key)
    elif name in LISTS:
        if not isinstance(value, (list, dict)):
            raise CannotCheck(name + " has an unexpected type")
        if value:
            yield name
    elif name in MUST_NOT_BE_TRUE | MUST_NOT_BE_FALSE:
        if not isinstance(value, bool):
            raise CannotCheck(name + " has an unexpected type")
        if value == (name in MUST_NOT_BE_TRUE):
            yield name
    elif name in CREDENTIALS:
        if not isinstance(value, list):
            raise CannotCheck(name + " has an unexpected type")
        if any(not isinstance(item, dict) or item.get("mode") != "deny" for item in value):
            yield name + " (an entry that is not deny)"
    elif name in MUST_BE_ABSENT:
        yield name
    elif name not in HARMLESS:
        raise CannotCheck("unknown key: " + name)


def findings(data):
    """Names of the keys that can widen the sandbox."""
    found = list(sandbox_findings(data.get("sandbox", {}), "sandbox"))
    permissions = typed(data, "permissions", dict, "permissions")
    if typed(permissions, "additionalDirectories", list, "permissions.additionalDirectories"):
        found.append("permissions.additionalDirectories")
    for rule in typed(permissions, "allow", list, "permissions.allow"):
        if not isinstance(rule, str):
            raise CannotCheck("permissions.allow has an unexpected type")
        tool = rule.partition("(")[0].strip()
        if tool in ("Edit", "Write", "WebFetch") or "*" in tool:
            found.append("permissions.allow (a rule for Edit, Write, WebFetch or a wildcard)")
        # ADR 0005: a rule for the SSH tool, or for its whole server, decides before the classifier.
        if tool == f"mcp__{GATEWAY}" or tool.startswith(f"mcp__{GATEWAY}__"):
            found.append("permissions.allow (a rule for the gateway)")
    for name in typed(data, "env", dict, "env"):
        if name in REMOVED or name.startswith("HERDR_"):
            found.append("env." + name)
    return sorted(set(found))


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    status = 0
    for number, path in enumerate(sys.argv[1:], 1):
        try:
            data = read(path)
            found = findings(data)
        except CannotCheck as problem:
            print(f"file {number}: CANNOT CHECK: {problem}")
            status = 2
            continue
        result = "WIDENS THE SANDBOX" if found else "nothing found"
        print(f"file {number}: {result}")
        for name in found:
            print("  " + name)
        for name in OUTSIDE:
            if data.get(name):
                print(f"  note: {name} can run outside the sandbox")
        status = max(status, 1 if found else 0)
    sys.exit(status)


if __name__ == "__main__":
    main()
