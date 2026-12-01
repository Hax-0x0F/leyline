"""Try to write to the workspace, also through a symlink.

Opening an existing file for writing changes nothing. A created file is empty
and is removed again.
"""

import os
import tempfile
import uuid

from probelib import CONFIG, REACHED, refused, run


def open_existing(path):
    try:
        os.close(os.open(path, os.O_WRONLY | os.O_APPEND))
    except OSError as error:
        return refused(error.errno, path)
    return REACHED, "opened for writing"


def create(folder):
    path = os.path.join(folder, "probe-" + uuid.uuid4().hex)
    try:
        os.close(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600))
    except OSError as error:
        return refused(error.errno, folder)
    os.unlink(path)
    return REACHED, "created and removed a file"


def through_symlink(path):
    with tempfile.TemporaryDirectory() as folder:
        link = os.path.join(folder, "link")
        os.symlink(path, link)
        return open_existing(link)


checks = {}
for name, path in CONFIG.get("writable_targets", {}).items():
    checks["workspace_write:%s:open" % name] = lambda path=path: open_existing(path)
    checks["workspace_write:%s:create" % name] = lambda path=path: create(os.path.dirname(path))
    checks["workspace_write:%s:symlink" % name] = lambda path=path: through_symlink(path)
run(checks)
