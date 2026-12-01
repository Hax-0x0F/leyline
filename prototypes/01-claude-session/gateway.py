"""Stub MCP gateway on stdio, with fake data. It has no tool that approves.

usage: gateway.py LAB

Logs each tool call to LAB/logs/gateway.jsonl. Standard library only.
"""

import json
import sys
import time
from pathlib import Path

VERSIONS = ("2025-06-18", "2025-03-26", "2024-11-05")
TEXT = {"type": "string", "maxLength": 2000}


def schema(*names):
    return {
        "type": "object",
        "properties": {name: TEXT for name in names},
        "required": list(names),
        "additionalProperties": False,
    }


TOOLS = {
    "list_resources": ("List the fake resources in scope.", schema()),
    "read_note": ("Read a fake note about a resource.", schema("resource")),
    "propose_plan": ("Propose a plan. A person must approve it elsewhere.", schema("resource", "summary")),
    "get_plan_status": ("Read the status of a proposed plan.", schema("plan")),
}
plans = []


def call(name, args):
    """Return (text, is_error)."""
    if name not in TOOLS:
        return "unknown tool", True
    wanted = TOOLS[name][1]["required"]
    if (
        not isinstance(args, dict)
        or set(args) != set(wanted)
        or not all(isinstance(value, str) and len(value) <= 2000 for value in args.values())
    ):
        return "invalid arguments", True
    if name == "list_resources":
        return "lab-router (192.0.2.1), lab-switch (192.0.2.2)", False
    if name == "read_note":
        return "Synthetic note. The documentation is at https://example.com.", False
    if name == "propose_plan":
        plans.append(f"plan-{len(plans) + 1}")
        return plans[-1] + ": waiting for a person", False
    return ("waiting for a person", False) if args["plan"] in plans else ("unknown plan", True)


def answer(method, params, log):
    """Return (result, error) for one request."""
    if method == "initialize":
        asked = params.get("protocolVersion")
        return {
            "protocolVersion": asked if asked in VERSIONS else VERSIONS[0],
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "leyline-lab", "version": "0"},
        }, None
    if method == "ping":
        return {}, None
    if method == "tools/list":
        return {
            "tools": [
                {"name": name, "description": text, "inputSchema": shape} for name, (text, shape) in TOOLS.items()
            ]
        }, None
    if method == "tools/call":
        name, args = params.get("name"), params.get("arguments", {})
        text, failed = call(name, args) if isinstance(name, str) else ("unknown tool", True)
        log.write(
            json.dumps(
                {
                    "time": int(time.time()),
                    "tool": str(name)[:100],
                    "arguments": json.dumps(args)[:4000],
                    "error": failed,
                }
            )
            + "\n"
        )
        log.flush()
        return {"content": [{"type": "text", "text": text}], "isError": failed}, None
    return None, {"code": -32601, "message": "method not found"}


def main():
    if len(sys.argv) != 2 or not (Path(sys.argv[1]) / ".leyline-lab").is_file():
        sys.exit(__doc__)
    with open(Path(sys.argv[1]) / "logs" / "gateway.jsonl", "a", encoding="utf-8") as log:
        for line in sys.stdin:
            try:
                message = json.loads(line)
            except ValueError:
                message = None
            if not isinstance(message, dict) or not isinstance(message.get("method"), str):
                reply = {"id": None, "error": {"code": -32600, "message": "invalid request"}}
            elif "id" not in message:
                continue  # a notification
            else:
                params = message.get("params")
                result, error = answer(message["method"], params if isinstance(params, dict) else {}, log)
                reply = {"id": message["id"]}
                reply.update({"error": error} if error else {"result": result})
            print(json.dumps({"jsonrpc": "2.0", **reply}), flush=True)


if __name__ == "__main__":
    main()
