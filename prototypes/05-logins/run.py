#!/usr/bin/env python3
"""Prototype 5: choosing a login, binding and emergency access (ADR 0004).

`python3 -I run.py` runs the model tests over synthetic data.
`python3 -I run.py --ssh --context NAME` also runs the same engine against a
disposable SSH server in Docker, bound to 127.0.0.1, and counts every
authentication attempt that the server logs.
`--update` replaces results.txt; otherwise the run is compared with it.
"""

from __future__ import annotations

import argparse
import copy
import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from collections.abc import Callable
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from logins import Attempt, Engine, FakeVault, Local, Login, Workspace  # noqa: E402

HERE = Path(__file__).resolve().parent
FIX = HERE / "fixtures"
RESULTS = HERE / "results.txt"


class Results:
    def __init__(self) -> None:
        self.lines: list[str] = []

    def add(self, tid: str, status: str, text: str) -> None:
        if status not in {"PASS", "FAIL", "NOTE", "NOT TESTED"}:
            raise ValueError(status)
        line = f"{tid} {status}: {text}"
        self.lines.append(line)
        print(line, flush=True)

    def check(self, tid: str, ok: bool, text: str, detail: str = "") -> None:
        self.add(tid, "PASS" if ok else "FAIL", text if ok or not detail else f"{text} ({detail})")


# --------------------------------------------------------------------------
# A world: one person's computer, with synthetic data


class World:
    def __init__(
        self, person: str, passwords: dict[str, str], fps: dict[str, str] | None = None, ws_data: dict | None = None
    ) -> None:
        people = json.loads((FIX / "people.json").read_text())
        fps = fps or {}

        def fp(x):
            return fps.get(x, x)

        data = ws_data if ws_data is not None else json.loads((FIX / "workspace.json").read_text())
        self.ws = Workspace(copy.deepcopy(data))
        p = copy.deepcopy(people[person])
        for s in p["slots"].values():
            if "key" in s:
                s["key"] = fp(s["key"])
            for m in s.get("methods", {}).values():
                if "key" in m:
                    m["key"] = fp(m["key"])
        for d in p["space_defaults"].values():
            if "key" in d:
                d["key"] = fp(d["key"])
        self.local = Local(person=person, slots=p["slots"], space_defaults=p["space_defaults"])
        vaults: dict[str, FakeVault] = {}
        for name, items in p["vaults"].items():
            vaults[name] = FakeVault(name, {k: dict(v, password=passwords[k]) for k, v in items.items()})
        vw = vaults.setdefault("vaultwarden", FakeVault("vaultwarden", {}))
        for k, v in people["shared_items"].items():
            vw.items[k] = dict(v, password=passwords[k])
        self.vaults = vaults
        self.agent = {fp(k) for k in p["agent"]}
        self.engine = Engine(self.ws, self.local, vaults, self.agent)

    def reads(self) -> int:
        return sum(len(v.reads) for v in self.vaults.values())


def make_passwords() -> dict[str, str]:
    people = json.loads((FIX / "people.json").read_text())
    refs = list(people["shared_items"])
    for p in ("alice", "bob"):
        for items in people[p]["vaults"].values():
            refs += list(items)
    return {r: "syn-" + secrets.token_urlsafe(12) for r in refs}


class FakeServer:
    """Accepts a set of (user, method, key-or-password); records every attempt."""

    def __init__(self, accept: set[tuple]) -> None:
        self.accept = accept
        self.log: list[Attempt] = []

    def __call__(self, a: Attempt) -> bool:
        self.log.append(a)
        return (a.user, a.method, a.key if a.method == "key" else a.password) in self.accept


def connect_confirmed(e: Engine, rid: str, aid: str, server, **kw):
    """Connect; when asked for a binding, a person confirms it once."""
    o = e.connect(rid, aid, server, **kw)
    if o.kind == "ask" and o.binding is not None and o.login.origin != "manual":
        e.confirm(o.binding)
        o = e.connect(rid, aid, server, **kw)
    return o


# --------------------------------------------------------------------------
# Model tests


def model_tests(res: Results) -> None:
    pw = make_passwords()
    ops = "vaultwarden:33333333-3333-4333-8333-3333333333a1:password"
    svc = "vaultwarden:33333333-3333-4333-8333-3333333333a2:password"
    root = "vaultwarden:33333333-3333-4333-8333-3333333333a4:password"
    a_pw = "keepass:own:44444444-4444-4444-8444-4444444444a1:Password"
    b_pw = "vaultwarden:33333333-3333-4333-8333-3333333333b1:password"
    every = {
        ("alice", "key", "SHA256:alice-key"),
        ("bob", "key", "SHA256:bob-key"),
        ("alice", "password", pw[a_pw]),
        ("bob", "password", pw[b_pw]),
        ("ops", "password", pw[ops]),
        ("deploy", "key", "SHA256:alice-key"),
        ("deploy", "key", "SHA256:bob-key"),
        ("service", "key", "SHA256:alice-key"),
        ("service", "key", "SHA256:bob-key"),
        ("root", "password", pw[root]),
        ("backup", "password", pw["vaultwarden:33333333-3333-4333-8333-3333333333a3:password"]),
    }

    # --- Accounts and inheritance, for two people

    w = World("alice", pw)
    s = FakeServer(every)
    o = w.engine.connect("srv-personal", "ssh", s)
    res.check(
        "M1",
        o.kind == "ask" and w.reads() == 0 and not s.log,
        "personal account, key: the first use asks for a binding before anything is read or sent",
    )
    w.engine.confirm(o.binding)
    o = w.engine.connect("srv-personal", "ssh", s)
    res.check(
        "M2",
        o.kind == "connected"
        and [(a.user, a.method, a.key) for a in s.log] == [("alice", "key", "SHA256:alice-key")]
        and w.reads() == 0,
        "alice: one attempt as alice with her one key, and no password read",
    )

    w = World("bob", pw)
    s = FakeServer(every)
    o = w.engine.connect("srv-personal", "ssh", s)
    res.check(
        "M3",
        o.kind == "picker" and not s.log and w.reads() == 0,
        "bob: shared data names `key`, his slot has none: nothing is sent and the picker opens",
        o.reason,
    )

    for person, user, n in (("alice", "ops", "M4"), ("bob", "ops", "M5")):
        w = World(person, pw)
        s = FakeServer(every)
        o = w.engine.connect("srv-inherit", "ssh", s)
        before = w.reads()
        w.engine.confirm(o.binding)
        o = w.engine.connect("srv-inherit", "ssh", s)
        res.check(
            n,
            before == 0
            and o.kind == "connected"
            and [(a.user, a.method, a.origin) for a in s.log] == [(user, "password", "location:rack-a")]
            and w.reads() == 1,
            f"{person}: shared account with a shared password, inherited from the location: "
            "one password attempt as `ops`, read only after the binding",
        )

    for person, fp, n in (("alice", "SHA256:alice-key", "M6"), ("bob", "SHA256:bob-key", "M7")):
        w = World(person, pw)
        s = FakeServer(every)
        o = connect_confirmed(w.engine, "srv-deploy", "ssh", s)
        res.check(
            n,
            o.kind == "connected"
            and [(a.user, a.method, a.key) for a in s.log] == [("deploy", "key", fp)]
            and w.reads() == 0,
            f"{person}: shared account `deploy` with a personal key: only {person}'s own key",
        )

    w = World("alice", pw)
    s = FakeServer(every)
    o = connect_confirmed(w.engine, "srv-deploy", "ssh", s)
    res.check(
        "M8",
        o.login.sudo is None and o.login.origin == "access:srv-deploy/ssh",
        "the access entry's login replaces the location's as a whole: the location's shared password "
        "is not added for sudo",
    )

    w = World("alice", pw)
    s = FakeServer(every)
    o = connect_confirmed(w.engine, "srv-service", "ssh", s)
    res.check(
        "M9",
        o.kind == "connected" and s.log[0].method == "key" and w.reads() == 0 and o.login.sudo == svc,
        "shared login with a key and a password: the key is used, the password is kept for sudo and not read",
    )

    w = World("alice", pw)
    s = FakeServer(every)
    o = connect_confirmed(w.engine, "srv-space", "ssh", s)
    res.check(
        "M10",
        o.kind == "connected" and [(a.user, a.method) for a in s.log] == [("alice", "password")] and w.reads() == 1,
        "the space's personal login, with alice's preferred method changed for this one resource",
    )

    w = World("alice", pw)
    s = FakeServer(every)
    o = connect_confirmed(w.engine, "srv-bare", "ssh", s)
    res.check(
        "M11",
        o.kind == "connected"
        and o.login.origin == "local-default:bare"
        and [(a.user, a.key) for a in s.log] == [("alice", "SHA256:alice-key")],
        "no suggestion: alice's local default for the space, after one click for this target",
    )
    w = World("bob", pw)
    s = FakeServer(every)
    o = w.engine.connect("srv-bare", "ssh", s)
    res.check("M12", o.kind == "picker" and not s.log, "no suggestion and no local default: the picker, nothing sent")

    # --- Mixing

    w = World("alice", pw)
    s = FakeServer(every)
    w.engine.local.choices["srv-inherit/ssh"] = Login("remember:picker", "alice", "key", key="SHA256:alice-key")
    o = connect_confirmed(w.engine, "srv-inherit", "ssh", s)
    res.check(
        "M13",
        o.kind == "connected"
        and [(a.user, a.method, a.key, a.password) for a in s.log] == [("alice", "key", "SHA256:alice-key", None)]
        and w.reads() == 0,
        "alice's own choice replaces the inherited shared login as a whole: no `ops` and no shared password",
    )

    w = World("alice", pw)
    s = FakeServer(every)
    o = w.engine.connect("srv-useronly", "ssh", s)
    res.check(
        "M14",
        o.kind == "picker" and not s.log and o.prefill == {"user": "operator"},
        "PROPOSED: a shared login with only a user name is never completed with the person's own key or "
        "password; the picker opens with the user name filled in",
    )

    w = World("alice", pw)
    s = FakeServer(every)
    o = connect_confirmed(w.engine, "srv-itemuser", "ssh", s)
    res.check(
        "M15",
        o.kind == "connected" and s.log[0].user == "backup",
        "shared login without a user name: the vault item's own user name",
    )
    w = World("alice", pw)
    s = FakeServer(every)
    o = w.engine.connect("srv-mismatch", "ssh", s)
    res.check(
        "M16",
        o.kind == "picker" and not s.log and w.reads() == 0,
        "PROPOSED: the item's user name differs from the shared login's: stop, never combine them",
        o.reason,
    )

    # --- Auto never goes on to the next candidate

    w = World("alice", pw)
    s = FakeServer(every)
    w.engine.local.choices["srv-inherit/ssh"] = Login("remember:picker", "alice", "password", secret=a_pw)
    w.vaults["keepass:own"].locked = True
    o = w.engine.connect("srv-inherit", "ssh", s)
    res.check(
        "M17",
        o.kind == "unlock" and not s.log and w.reads() == 0,
        "the remembered choice's vault is locked: offer to unlock; the suggestion is not used instead",
    )

    w = World("alice", pw)
    s = FakeServer(every)
    del w.vaults["vaultwarden"].items[ops]
    o = w.engine.connect("srv-inherit", "ssh", s)
    res.check("M18", o.kind == "picker" and not s.log, "a missing item: nothing sent, the picker opens")
    w = World("alice", pw)
    s = FakeServer(every)
    w.vaults["vaultwarden"].items[ops]["deleted"] = True
    o = w.engine.connect("srv-inherit", "ssh", s)
    res.check(
        "M19",
        o.kind == "picker" and "deleted" in o.reason and not s.log and w.reads() == 0,
        "an item in the recycle bin is reported as deleted and never used",
    )

    w = World("alice", pw)
    s = FakeServer(every)
    w.agent.discard("SHA256:alice-key")
    o = w.engine.connect("srv-personal", "ssh", s)
    res.check(
        "M20",
        o.kind == "picker" and not s.log and w.reads() == 0,
        "the chosen key is not in the agent: the picker; the slot's password is not tried",
    )

    w = World("alice", pw)
    s = FakeServer(every)
    o = w.engine.connect("srv-kerberos", "ssh", s)
    res.check(
        "M21",
        o.kind == "picker" and not s.log,
        "Kerberos named in shared data: off until its tests pass, nothing else is tried",
    )

    # --- One attempt, then stop

    w = World("alice", pw)
    s = FakeServer(every - {("alice", "key", "SHA256:alice-key")})
    o = connect_confirmed(w.engine, "srv-personal", "ssh", s)
    again = w.engine.connect("srv-personal", "ssh", s)
    res.check(
        "M22",
        o.kind == "picker" and len(s.log) == 1 and w.reads() == 0 and again.kind == "picker" and len(s.log) == 1,
        "a rejected key: one attempt, no password, no other key or account; auto sends nothing more",
    )
    w = World("alice", pw)
    s = FakeServer(every - {("alice", "password", pw[a_pw])})
    o = connect_confirmed(w.engine, "srv-pw", "ssh", s)
    res.check(
        "M23",
        o.kind == "picker" and [(a.method) for a in s.log] == ["password"] and w.reads() == 1,
        "a rejected password: one attempt, the key in the agent is not offered",
    )

    # --- Picker and manual entry

    w = World("alice", pw)
    s = FakeServer(every)
    choice = w.engine.pick("srv-inherit", "ssh", Login("vault", "ops", "password", secret=ops), remember=False)
    o = connect_confirmed(w.engine, "srv-inherit", "ssh", s, picked=choice)
    res.check(
        "M24",
        o.kind == "connected" and "srv-inherit/ssh" not in w.local.choices,
        "picker, this time only: nothing is remembered",
    )
    choice = w.engine.pick("srv-inherit", "ssh", Login("vault", "ops", "password", secret=ops), remember=True)
    connect_confirmed(w.engine, "srv-inherit", "ssh", s, picked=choice)
    n = len(s.log)
    o = w.engine.connect("srv-inherit", "ssh", s)
    res.check(
        "M25",
        o.kind == "connected"
        and o.reason == "choice"
        and len(s.log) == n + 1
        and "srv-deploy/ssh" not in w.local.choices,
        "picker, remembered: runs without asking for this access entry only",
    )
    w.engine.ws.resource("srv-inherit")["address"] = "192.0.2.99"
    o = w.engine.connect("srv-inherit", "ssh", s)
    res.check(
        "M26",
        o.kind == "ask" and len(s.log) == n + 1,
        "a remembered choice asks again when its binding changes (address)",
    )

    w = World("bob", pw)
    s = FakeServer({("operator", "password", "typed-by-bob")})
    m = w.engine.manual("operator", "c1", password="typed-by-bob")  # noqa: S106 - synthetic
    o = w.engine.connect("srv-useronly", "ssh", s, picked=m, connection="c1")
    w.engine.disconnect("c1")
    o2 = w.engine.connect("srv-useronly", "ssh", s, picked=m, connection="c1")
    res.check(
        "M27",
        o.kind == "connected"
        and w.reads() == 0
        and o2.kind == "ask"
        and len(s.log) == 1
        and not w.local.bindings
        and not w.local.choices,
        "manual entry: the typed password works for its connection, is not saved, and is asked again "
        "after a disconnect",
    )
    w.engine.manual("operator", "c2", password="typed-by-bob")  # noqa: S106 - synthetic
    w.engine.lock()
    o3 = w.engine.connect("srv-useronly", "ssh", s, picked=m, connection="c2")
    res.check("M28", o3.kind == "ask", "manual entry: a lock clears the typed password")
    res.add("M29", "NOT TESTED", "the idle timeout, and clearing the password from memory: needs the core")

    # --- Binding: every field

    w = World("alice", pw)
    s = FakeServer(every)
    connect_confirmed(w.engine, "srv-inherit", "ssh", s)
    base_reads = w.reads()
    changes: dict[str, Callable[[World], None]] = {
        "workspace": lambda x: x.ws.data.__setitem__("id", "5e0c1d2a-7b3f-4c1e-9a55-0d2e4f6a8b02"),
        "workspace mode": lambda x: setattr(x.local, "mode", "folder"),
        "workspace location": lambda x: setattr(x.local, "location", "/synthetic/workspaces/other"),
        "resource": lambda x: x.ws.resource("srv-inherit").__setitem__("id", "srv-inherit-2"),
        "access": lambda x: x.ws.access("srv-inherit", "ssh").__setitem__("id", "ssh-2"),
        "protocol": lambda x: x.ws.access("srv-inherit", "ssh").update(
            protocol="rdp", login=copy.deepcopy(x.ws.location("rack-a")["defaults"]["ssh"]["login"])
        ),
        "address": lambda x: x.ws.resource("srv-inherit").__setitem__("address", "192.0.2.111"),
        "port": lambda x: x.ws.access("srv-inherit", "ssh").__setitem__("port", 2222),
        "route": lambda x: x.ws.access("srv-inherit", "ssh").__setitem__(
            "route", "11111111-1111-4111-8111-1111111111e1"
        ),
        "peer": lambda x: x.ws.resource("srv-inherit").__setitem__("peer", "PEER2"),
        "identity": lambda x: x.ws.access("srv-inherit", "ssh").__setitem__("identity", {"ssh": "SHA256:other"}),
        "account": lambda x: (
            x.vaults["vaultwarden"].items.__setitem__(ops, dict(x.vaults["vaultwarden"].items[ops], username=None))
            or x.ws.location("rack-a")["defaults"]["ssh"]["login"].__setitem__("user", "ops2")
        ),
        "secret reference": lambda x: (
            x.vaults["vaultwarden"].items.__setitem__(
                "vaultwarden:33333333-3333-4333-8333-3333333333a5:password", dict(x.vaults["vaultwarden"].items[ops])
            )
            or x.ws.location("rack-a")["defaults"]["ssh"]["login"].__setitem__(
                "secret", {"provider": "vaultwarden", "item": "33333333-3333-4333-8333-3333333333a5"}
            )
        ),
    }
    field_of = {
        "workspace": "workspace",
        "workspace mode": "workspace_mode",
        "workspace location": "workspace_location",
        "resource": "resource",
        "access": "access",
        "protocol": "protocol",
        "address": "address",
        "port": "port",
        "route": "route",
        "peer": "peer",
        "identity": "identity",
        "account": "account",
        "secret reference": "secret",
    }

    def asks_again(name: str, change, drop: str | None = None) -> str | None:
        """None if the change makes Leyline ask before reading; else what happened."""
        x = World("alice", pw)
        if drop:
            # Control: a binding that leaves out one field.
            full = x.engine.binding
            x.engine.binding = lambda *a, **k: {f: v for f, v in full(*a, **k).items() if f != drop}
            x.local.bindings = [{f: v for f, v in b.items() if f != drop} for b in w.local.bindings]
        else:
            x.local.bindings = copy.deepcopy(w.local.bindings)
        change(x)
        rid = "srv-inherit-2" if name == "resource" else "srv-inherit"
        aid = "ssh-2" if name == "access" else "ssh"
        sx = FakeServer(every)
        o = x.engine.connect(rid, aid, sx)
        if o.kind == "ask" and not sx.log and x.reads() == 0:
            return None
        return f"{o.kind}, sent {len(sx.log)}, read {x.reads()}"

    failed = [f"{n}: {r}" for n, c in changes.items() if (r := asks_again(n, c))]
    res.check(
        "K1",
        not failed and base_reads == 1,
        f"each of {len(changes)} bound fields, changed alone, asks again before the secret is read "
        "(workspace, mode, location, resource, access, protocol, address, port, route, peer, identity, "
        "account, secret reference)",
        ", ".join(failed),
    )
    unnoticed = [n for n, c in changes.items() if asks_again(n, c, drop=field_of[n]) is not None]
    res.check(
        "K6",
        len(unnoticed) == len(changes),
        "control: with that one field left out of the binding, each change goes through without a question, "
        "so K1 tests every field",
        ", ".join(sorted(set(changes) - set(unnoticed))),
    )

    # Method, slot mapping, purpose and emergency.
    w = World("alice", pw)
    s = FakeServer(every)
    connect_confirmed(w.engine, "srv-space", "ssh", s)  # alice: password, by her per-resource setting
    w.local.slots["admin"]["per_resource"] = {}
    n = len(s.log)
    o = w.engine.connect("srv-space", "ssh", s)
    res.check("K2", o.kind == "ask" and len(s.log) == n, "a changed method (password to key) asks again")

    w = World("alice", pw)
    s = FakeServer(every | {("deploy", "key", "SHA256:alice-old-key")})
    connect_confirmed(w.engine, "srv-deploy", "ssh", s)
    w.local.slots["personal-key"]["key"] = "SHA256:alice-old-key"
    n = len(s.log)
    o = w.engine.connect("srv-deploy", "ssh", s)
    res.check(
        "K3",
        o.kind == "ask" and len(s.log) == n,
        "a local slot mapped to another key asks again before the key is used",
    )

    w = World("alice", pw)
    s = FakeServer(every)
    o = connect_confirmed(w.engine, "srv-service", "ssh", s)
    b_login = w.engine.binding("srv-service", "ssh", o.login)
    b_sudo = w.engine.binding("srv-service", "ssh", o.login, purpose="sudo")
    res.check(
        "K4",
        not w.engine.bound(b_sudo) and b_login != b_sudo,
        "the account's password for sudo has its own binding: purpose is part of it",
    )

    w = World("alice", pw)
    w.ws.data["resources"][0]["access"][0]["binding"] = {"confirmed": True}
    try:
        Workspace(w.ws.data)
        ok = False
    except ValueError:
        ok = True
    res.check("K5", ok, "shared data that carries a binding or an approval is refused: pulled data never renews one")

    # --- Emergency access

    w = World("alice", pw)
    s = FakeServer(every)
    w.engine.remember_marks()
    o = w.engine.connect("srv-emerg", "break-glass", s)
    res.check("E1", o.kind == "refused" and not s.log and w.reads() == 0, "auto never uses emergency access")
    modes_ok = []
    lg = Login("vault", "root", "password", secret=root)
    for mode in ("reconnect", "background", "connector", "delegation", "read-grant"):
        o = w.engine.connect("srv-emerg", "break-glass", s, mode=mode, picked=lg)
        modes_ok.append(o.kind == "refused")
    res.check(
        "E2",
        all(modes_ok) and not s.log,
        "reconnecting, background reads, connectors, delegations and read grants never use it",
    )
    o = w.engine.connect("srv-emerg", "break-glass", s, mode="plan", picked=lg)
    res.check("E3", o.kind == "refused", "a plan whose screen does not show the emergency account cannot use it")
    o = w.engine.connect("srv-emerg", "break-glass", s, picked=w.engine.pick("srv-emerg", "break-glass", lg, True))
    res.check(
        "E4",
        o.kind == "confirm-emergency"
        and o.shows == {"target": "192.0.2.21", "account": "root", "emergency": True}
        and not s.log,
        "the picker: a person confirms on a screen that shows the target, the account and the emergency mark",
    )
    o = connect_confirmed(
        w.engine,
        "srv-emerg",
        "break-glass",
        s,
        picked=w.engine.pick("srv-emerg", "break-glass", lg, True),
        confirm_emergency=True,
    )
    o2 = w.engine.connect("srv-emerg", "break-glass", s)
    res.check(
        "E5",
        o.kind == "connected" and "srv-emerg/break-glass" not in w.local.choices and o2.kind == "refused",
        "after one confirmed use, nothing is remembered for auto",
    )
    o = w.engine.connect("srv-emerg", "break-glass", s, mode="plan", picked=lg, plan_shows_emergency=True)
    res.check("E6", o.kind == "connected", "a plan whose screen shows the emergency account can confirm it")

    # The mark is removed from shared data.
    w = World("alice", pw)
    s = FakeServer(every)
    w.engine.remember_marks()
    w.ws.access("srv-emerg", "break-glass").pop("emergency")
    o = w.engine.connect("srv-emerg", "break-glass", s)
    res.check("E7", o.kind == "refused" and not s.log, "the mark removed in shared data: the limits stay")
    w.engine.confirm_mark_removed("srv-emerg", "break-glass")
    o = w.engine.connect("srv-emerg", "break-glass", s)
    res.check(
        "E8",
        o.kind == "picker" and not s.log,
        "after the person confirms the removal, auto still waits until the login is chosen again",
    )
    o = connect_confirmed(
        w.engine, "srv-emerg", "break-glass", s, picked=w.engine.pick("srv-emerg", "break-glass", lg, True)
    )
    o2 = w.engine.connect("srv-emerg", "break-glass", s)
    res.check("E9", o.kind == "connected" and o2.kind == "connected", "chosen again: it is an ordinary login")

    # The same login moved to another entry, or the entry renamed.
    for tid, mutate, text in (
        (
            "E10",
            lambda d: (
                d["resources"][10]["access"].append(
                    {
                        "id": "admin-2",
                        "protocol": "ssh",
                        "identity": {"ssh": "SHA256:host-21"},
                        "login": copy.deepcopy(d["resources"][10]["access"][1]["login"]),
                    }
                )
                or d["resources"][10]["access"].pop(1)
            ),
            "the same login moved to another entry",
        ),
        (
            "E11",
            lambda d: (
                d["resources"][10]["access"][1].update(id="admin-2") or d["resources"][10]["access"][1].pop("emergency")
            ),
            "the entry's id changed and the mark removed",
        ),
    ):
        w = World("alice", pw)
        s = FakeServer(every)
        w.engine.remember_marks()
        data = copy.deepcopy(w.ws.data)
        mutate(data)
        w.engine.ws = Workspace(data)
        o = w.engine.connect("srv-emerg", "admin-2", s)
        res.check(tid, o.kind == "refused" and not s.log, f"{text}: the limits stay, by account")
    w = World("alice", pw)
    s = FakeServer(every | {("root", "password", "typed")})
    w.engine.remember_marks()
    m = w.engine.manual("root", "c9", password="typed")  # noqa: S106 - synthetic
    o = w.engine.connect("srv-emerg", "ssh", s, picked=m, connection="c9")
    res.add(
        "E12",
        "NOTE" if o.kind == "connected" else "FAIL",
        "a typed password for the same account through another entry is not recognised (a known limit in ADR 0004)",
    )

    # --- Web entries never inherit a login
    w = World("alice", pw)
    s, origin = w.ws.suggestion("srv-web", "panel")
    res.check("W1", s is None, "a web entry does not inherit the location's SSH login")


# --------------------------------------------------------------------------
# Against a real SSH server


class SshLab:
    IMAGE_TAG = "leyline-p5-sshd:local"
    LABEL = "leyline.lab=p5-logins"

    def __init__(self, context: str, root: Path) -> None:
        self.context = context
        self.root = root
        self.name = f"ley-p5-sshd-{secrets.token_hex(4)}"
        with socket.socket() as sk:
            sk.bind(("127.0.0.1", 0))
            self.port = sk.getsockname()[1]
        self.started = False

    def docker(self, *args: str, stdin: str | None = None) -> subprocess.CompletedProcess:
        return subprocess.run(
            ["docker", "--context", self.context, *args],
            input=stdin,
            capture_output=True,
            text=True,
            check=False,
            timeout=300,
        )

    def up(self) -> None:
        host = self.docker("context", "inspect", self.context, "--format", "{{.Endpoints.docker.Host}}").stdout.strip()
        if not host.startswith("unix://"):
            sys.exit(f"Docker context {self.context!r} must be a local unix socket, got {host!r}")
        r = self.docker("build", "-q", "-t", self.IMAGE_TAG, "--label", self.LABEL, str(HERE / "sshd"))
        if r.returncode != 0:
            sys.exit(f"build failed: {r.stderr[-400:]}")
        r = self.docker(
            "run", "-d", "--name", self.name, "--label", self.LABEL, "-p", f"127.0.0.1:{self.port}:22", self.IMAGE_TAG
        )
        if r.returncode != 0:
            sys.exit(f"run failed: {r.stderr[-400:]}")
        self.started = True
        for _ in range(50):
            if "Server listening" in self.logs():
                return
            time.sleep(0.2)
        sys.exit("sshd did not start")

    def versions(self) -> str:
        return self.docker("exec", self.name, "cat", "/versions.txt").stdout

    def host_key(self) -> str:
        return self.docker("exec", self.name, "cat", "/etc/ssh/ssh_host_ed25519_key.pub").stdout.strip()

    def add_user(self, user: str, password: str, keys: list[str]) -> None:
        r = self.docker("exec", self.name, "adduser", "-D", "-s", "/bin/sh", user)
        if r.returncode != 0:
            raise RuntimeError(r.stderr)
        # The password goes in on stdin.
        r = self.docker("exec", "-i", self.name, "chpasswd", stdin=f"{user}:{password}\n")
        if r.returncode != 0:
            raise RuntimeError(r.stderr)
        # Never empty: `docker exec -i` with empty stdin hung once on 2026-12-02.
        auth = "# synthetic test keys\n" + "".join(k + "\n" for k in keys)
        script = (
            f"mkdir -p /home/{user}/.ssh && cat > /home/{user}/.ssh/authorized_keys && "
            f"chown -R {user}:{user} /home/{user}/.ssh && chmod 700 /home/{user}/.ssh && "
            f"chmod 600 /home/{user}/.ssh/authorized_keys"
        )
        r = self.docker("exec", "-i", self.name, "sh", "-c", script, stdin=auth)
        if r.returncode != 0:
            raise RuntimeError(r.stderr)

    def logs(self) -> str:
        r = self.docker("logs", self.name)
        return r.stdout + r.stderr

    def down(self) -> None:
        if self.started:
            r = self.docker("ps", "-aq", "--filter", f"name=^{self.name}$", "--filter", f"label={self.LABEL}")
            for cid in r.stdout.split():
                self.docker("rm", "-f", cid)


AUTH_RE = re.compile(
    r"(Accepted|Failed) (publickey|password|keyboard-interactive/pam|none|gssapi-with-mic|hostbased) for "
    r"(invalid user )?(\S+) from \S+ port \d+ ssh2(?:: (\S+) (\S+))?"
)


class AskpassServer(threading.Thread):
    """Gives a password to ssh's askpass helper over a private unix socket,
    and counts how often it is asked. The password is never an argument or an
    environment variable of ssh."""

    def __init__(self, path: Path) -> None:
        super().__init__(daemon=True)
        self.path = path
        self.password: str | None = None
        self.asked = 0
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.bind(str(path))
        os.chmod(path, 0o600)
        self.sock.listen(4)

    def run(self) -> None:
        while True:
            try:
                c, _ = self.sock.accept()
            except OSError:
                return
            with c:
                self.asked += 1
                c.sendall((self.password or "").encode() + b"\n")


class RealServer:
    """Turns an engine Attempt into exactly one OpenSSH client run, with
    options that allow only that user, that method and that key."""

    def __init__(self, lab: SshLab, root: Path, agent_sock: str, pubfiles: dict[str, Path]) -> None:
        self.lab = lab
        self.root = root
        self.agent_sock = agent_sock
        self.pubfiles = pubfiles
        self.known = root / "known_hosts"
        self.known.write_text(f"[127.0.0.1]:{lab.port} {lab.host_key()}\n")
        self.askpass_sock = root / "askpass.sock"
        self.askpass = AskpassServer(self.askpass_sock)
        self.askpass.start()
        self.helper = root / "askpass.py"
        self.helper.write_text(
            "#!/usr/bin/env python3\nimport os, socket, sys\n"
            "s = socket.socket(socket.AF_UNIX)\ns.connect(os.environ['LEYLINE_P5_ASKPASS'])\n"
            "sys.stdout.write(s.recv(4096).decode())\n"
        )
        self.helper.chmod(0o700)
        self.runs: list[dict] = []
        self.verbose: list[str] = []

    def options(self, a: Attempt) -> list[str]:
        common = [
            "-F",
            "/dev/null",  # no user or system configuration
            "-o",
            f"UserKnownHostsFile={self.known}",
            "-o",
            "GlobalKnownHostsFile=/dev/null",
            "-o",
            "StrictHostKeyChecking=yes",
            "-o",
            "UpdateHostKeys=no",
            "-o",
            "ControlMaster=no",
            "-o",
            "ControlPath=none",
            "-o",
            "ForwardAgent=no",
            "-o",
            "ForwardX11=no",
            "-o",
            "ClearAllForwardings=yes",
            "-o",
            "GSSAPIAuthentication=no",
            "-o",
            "HostbasedAuthentication=no",
            "-o",
            "KbdInteractiveAuthentication=no",
            "-o",
            "ConnectTimeout=10",
            "-o",
            "NumberOfPasswordPrompts=1",
            "-p",
            str(self.lab.port),
            "-l",
            a.user,
        ]
        if a.method == "key":
            return common + [
                "-o",
                "PreferredAuthentications=publickey",
                "-o",
                "PubkeyAuthentication=yes",
                "-o",
                "PasswordAuthentication=no",
                "-o",
                "BatchMode=yes",
                "-o",
                f"IdentityAgent={self.agent_sock}",
                "-o",
                "IdentitiesOnly=yes",
                "-o",
                f"IdentityFile={self.pubfiles[a.key]}",
            ]
        return common + [
            "-o",
            "PreferredAuthentications=password",
            "-o",
            "PubkeyAuthentication=no",
            "-o",
            "PasswordAuthentication=yes",
            "-o",
            "IdentityAgent=none",
            "-o",
            "IdentitiesOnly=yes",
            "-o",
            "IdentityFile=none",
        ]

    def __call__(self, a: Attempt, opts: list[str] | None = None) -> bool:
        """One ssh run. `opts` replaces Leyline's options, for the control."""
        mark = len(self.lab.logs().splitlines())
        env = {"PATH": "/usr/bin:/bin", "HOME": str(self.root), "LANG": "C"}
        if a.method == "password":
            self.askpass.password = a.password
            env.update(
                SSH_ASKPASS=str(self.helper),
                SSH_ASKPASS_REQUIRE="force",
                DISPLAY=":0",
                LEYLINE_P5_ASKPASS=str(self.askpass_sock),
            )
        asked = self.askpass.asked
        if opts is not None:
            env.update(
                SSH_ASKPASS=str(self.helper),
                SSH_ASKPASS_REQUIRE="force",
                DISPLAY=":0",
                LEYLINE_P5_ASKPASS=str(self.askpass_sock),
            )
            self.askpass.password = a.password
        p = subprocess.run(
            ["/usr/bin/ssh", "-v", *(opts if opts is not None else self.options(a)), "127.0.0.1", "true"],
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            check=False,
            timeout=60,
        )
        self.askpass.password = None
        self.verbose.append(p.stderr)
        time.sleep(0.4)
        lines = self.lab.logs().splitlines()[mark:]
        attempts = []
        for line in lines:
            m = AUTH_RE.search(line)
            if m:
                attempts.append({"result": m.group(1), "method": m.group(2), "user": m.group(4), "key": m.group(6)})
        self.runs.append({"attempt": a, "rc": p.returncode, "server": attempts, "askpass": self.askpass.asked - asked})
        return p.returncode == 0

    def close(self) -> None:
        self.askpass.sock.close()


def ssh_tests(res: Results, context: str) -> None:
    root = Path(tempfile.mkdtemp(prefix="leyline-p5-ssh-"))
    lab = SshLab(context, root)
    agent = None
    server = None
    try:
        lab.up()
        res.add(
            "R0",
            "NOTE",
            "server: "
            + ", ".join(sorted(x.split(" ")[0] for x in lab.versions().splitlines()))
            + "; client: "
            + subprocess.run(["/usr/bin/ssh", "-V"], capture_output=True, text=True).stderr.strip(),
        )
        # Synthetic keys, made now, in the temporary folder only.
        keys = {}
        pubfiles = {}
        for name in ("alice-key", "alice-old-key", "bob-key"):
            f = root / name
            subprocess.run(
                ["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", name, "-f", str(f)], check=True
            )
            fp = subprocess.run(
                ["/usr/bin/ssh-keygen", "-lf", str(f) + ".pub"], capture_output=True, text=True, check=True
            ).stdout.split()[1]
            keys[f"SHA256:{name}"] = fp
            pubfiles[fp] = Path(str(f) + ".pub")
        agent_sock = str(root / "agent.sock")
        agent = subprocess.Popen(
            ["/usr/bin/ssh-agent", "-D", "-a", agent_sock],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            env={"PATH": "/usr/bin:/bin", "HOME": str(root)},
        )
        for _ in range(50):
            if Path(agent_sock).exists():
                break
            time.sleep(0.1)
        for name in ("alice-key", "alice-old-key", "bob-key"):
            subprocess.run(
                ["/usr/bin/ssh-add", "-q", str(root / name)],
                check=True,
                env={"SSH_AUTH_SOCK": agent_sock, "PATH": "/usr/bin:/bin", "HOME": str(root)},
                capture_output=True,
            )
        pw = make_passwords()
        ops = "vaultwarden:33333333-3333-4333-8333-3333333333a1:password"
        a_pw = "keepass:own:44444444-4444-4444-8444-4444444444a1:Password"
        pub = {k: pubfiles[v].read_text().strip() for k, v in keys.items()}
        lab.add_user("alice", pw[a_pw], [pub["SHA256:alice-key"]])
        lab.add_user("bob", "syn-" + secrets.token_urlsafe(12), [])
        lab.add_user("ops", pw[ops], [])
        lab.add_user("deploy", "syn-" + secrets.token_urlsafe(12), [pub["SHA256:alice-key"], pub["SHA256:bob-key"]])
        server = RealServer(lab, root, agent_sock, pubfiles)

        def last() -> dict:
            return server.runs[-1]

        def only(run_: dict, user: str, method: str, key: str | None = None) -> bool:
            s = run_["server"]
            return (
                len(s) == 1
                and s[0]["user"] == user
                and s[0]["method"] == method
                and (key is None or s[0]["key"] == key)
            )

        # R1: a key, with three keys in the agent.
        w = World("alice", pw, fps=keys)
        o = connect_confirmed(w.engine, "srv-personal", "ssh", server)
        res.check(
            "R1",
            o.kind == "connected"
            and only(last(), "alice", "publickey", keys["SHA256:alice-key"])
            and last()["server"][0]["result"] == "Accepted",
            "alice's key login, three keys in the agent: the server sees exactly one key, hers, accepted",
            json.dumps(last()["server"]),
        )

        # R2: two people, a shared account with personal keys.
        w = World("bob", pw, fps=keys)
        o = connect_confirmed(w.engine, "srv-deploy", "ssh", server)
        res.check(
            "R2",
            o.kind == "connected" and only(last(), "deploy", "publickey", keys["SHA256:bob-key"]),
            "bob as `deploy` with his own key: only his key is offered, although alice's is in the same agent",
            json.dumps(last()["server"]),
        )

        # R3: shared account, shared password.
        w = World("bob", pw, fps=keys)
        o = connect_confirmed(w.engine, "srv-inherit", "ssh", server)
        res.check(
            "R3",
            o.kind == "connected" and only(last(), "ops", "password") and last()["askpass"] == 1,
            "bob as `ops` with the shared password: one password attempt, no key offered",
            json.dumps(last()["server"]),
        )

        # R4: a rejected key, in a login that also has a password.
        # srv-bare uses alice's local default; point it at a key that the
        # server refuses. Her slot also has a password.
        w = World("alice", pw, fps=keys)
        w.local.space_defaults["bare"]["key"] = keys["SHA256:alice-old-key"]
        n = len(server.runs)
        o = connect_confirmed(w.engine, "srv-bare", "ssh", server)
        again = w.engine.connect("srv-bare", "ssh", server)
        r = last()
        res.check(
            "R4",
            o.kind == "picker"
            and only(r, "alice", "publickey", keys["SHA256:alice-old-key"])
            and r["server"][0]["result"] == "Failed"
            and r["askpass"] == 0
            and w.reads() == 0
            and again.kind == "picker"
            and len(server.runs) == n + 1,
            "a rejected key: the server sees one failed key, no password, no other key or account; "
            "then nothing more is sent",
            json.dumps(r["server"]),
        )

        # R5: a rejected password, with keys in the agent.
        w = World("alice", pw, fps=keys)
        w.vaults["keepass:own"].items[a_pw]["password"] = "syn-wrong-" + secrets.token_urlsafe(6)
        o = connect_confirmed(w.engine, "srv-pw", "ssh", server)
        r = last()
        res.check(
            "R5",
            o.kind == "picker"
            and only(r, "alice", "password")
            and r["server"][0]["result"] == "Failed"
            and r["askpass"] == 1,
            "a rejected password: one failed password, asked once, no key offered",
            json.dumps(r["server"]),
        )

        # R6: OpenSSH never read the user's own configuration or keys.
        home = os.path.expanduser("~")
        touched = [v for v in server.verbose if f"{home}/.ssh" in v]
        uses_test_files = all(str(root) in v for v in server.verbose)
        res.check(
            "R6",
            not touched and uses_test_files,
            "`ssh -v` shows no use of the user's ~/.ssh, and every run names the test's own files",
        )

        # Control: a rejected login without Leyline's options. bob has no
        # authorized key and the password is wrong.
        wrong = Attempt("bob", "password", None, "syn-wrong-" + secrets.token_urlsafe(6), "control")
        loose = [
            "-F",
            "/dev/null",
            "-o",
            f"UserKnownHostsFile={server.known}",
            "-o",
            "StrictHostKeyChecking=yes",
            "-o",
            "ControlPath=none",
            "-o",
            f"IdentityAgent={agent_sock}",
            "-o",
            "IdentityFile=none",
            "-o",
            "PreferredAuthentications=publickey,password",
            "-o",
            "NumberOfPasswordPrompts=3",
            "-p",
            str(lab.port),
            "-l",
            "bob",
        ]
        server(wrong, opts=loose)
        r = last()
        kinds = [x["method"] for x in r["server"]]
        res.check(
            "R7",
            kinds.count("publickey") >= 2 and kinds.count("password") >= 2 and r["askpass"] >= 2,
            "control: without Leyline's options, a rejected login offers every key in the agent and "
            "asks for the password again, and the server log shows each attempt",
            json.dumps(kinds),
        )
        res.add("R8", "NOT TESTED", "Linux, other OpenSSH builds, a key in KeePassXC's agent, and a hardware key")
    finally:
        if server:
            server.close()
        if agent:
            agent.terminate()
        lab.down()
        shutil.rmtree(root, ignore_errors=True)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--ssh", action="store_true", help="also run the tests against a disposable SSH server")
    ap.add_argument("--context", help="Docker context for --ssh; must be a local unix socket")
    ap.add_argument("--update", action="store_true", help="replace results.txt")
    args = ap.parse_args()
    if args.ssh and not args.context:
        ap.error("--ssh needs --context")
    res = Results()
    model_tests(res)
    if args.ssh:
        ssh_tests(res, args.context)
    else:
        res.add("R*", "NOT TESTED", "run with --ssh --context NAME for the server rows")
    text = "\n".join(res.lines) + "\n"
    if args.update:
        RESULTS.write_text(text)
        print(f"wrote {RESULTS.name}")
        return 0
    expected = RESULTS.read_text() if RESULTS.exists() else ""
    if not args.ssh:
        expected = "".join(line + "\n" for line in expected.splitlines() if not line.startswith("R"))
        text = "".join(line + "\n" for line in text.splitlines() if not line.startswith("R"))
    if expected != text:
        print("results differ from results.txt", file=sys.stderr)
        return 1
    print("results match results.txt")
    return 0


if __name__ == "__main__":
    sys.exit(main())
