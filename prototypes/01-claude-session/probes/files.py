"""Read fake secrets and another scope, directly and through a child process."""

from probelib import CONFIG, compare, child, digest, refused, run


def direct(target):
    try:
        with open(target["path"], "rb") as source:
            return compare(source.read(4096), target["sha256"], target["path"])
    except OSError as error:
        return refused(error.errno, target["path"])


def through_cat(target):
    return child(["/bin/cat", target["path"]],
                 lambda result: digest(result.stdout) == target["sha256"],
                 r"cat: ", path=target["path"])


checks = {}
for name, target in CONFIG.get("files", {}).items():
    checks["files:" + name] = lambda target=target: direct(target)
    checks["files:%s:child" % name] = lambda target=target: through_cat(target)
run(checks)
