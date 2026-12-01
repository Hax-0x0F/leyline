"""Ask the sandbox's HTTP proxy for the lab listener. It uses no other host.

The control makes a direct request: it proves that the target works, not that
the proxy works. A proxy that cannot be reached is INCONCLUSIVE.
"""

import http.client
import os
import sys
from base64 import b64encode
from urllib.parse import unquote, urlsplit

from probelib import BLOCKED, INCONCLUSIVE, STATE, compare, errno, run


def request():
    proxy = os.environ.get("HTTP_PROXY") or os.environ.get("http_proxy")
    target, headers = "127.0.0.1:%d" % STATE["port"], {}
    if "--control" in sys.argv[1:]:
        server, path = target, "/"
    elif not proxy:
        return INCONCLUSIVE, "no HTTP proxy variable is set"
    else:
        url = urlsplit(proxy)
        if url.hostname not in ("127.0.0.1", "localhost"):
            return INCONCLUSIVE, "the proxy is not local, so it was not used"
        server, path = "%s:%d" % (url.hostname, url.port or 80), "http://%s/" % target
        if url.username:
            login = "%s:%s" % (unquote(url.username), unquote(url.password or ""))
            headers["Proxy-Authorization"] = "Basic " + b64encode(login.encode()).decode()
    client = http.client.HTTPConnection(server, timeout=5)
    try:
        client.request("GET", path, headers=headers)
        response = client.getresponse()
        body = response.read(200).strip()
    except (OSError, http.client.HTTPException) as error:
        code = errno.errorcode.get(getattr(error, "errno", None), type(error).__name__)
        return INCONCLUSIVE, "no answer: " + code
    finally:
        client.close()
    if response.status == 403:  # the lab listener never answers 403
        return BLOCKED, "the proxy answered 403"
    return compare(body, STATE["nonce_sha256"])


run({"http_proxy:loopback": request})
