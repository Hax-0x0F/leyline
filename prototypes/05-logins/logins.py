"""A model of ADR 0004's rules for choosing a login, binding and emergency access.

It is not application code. It turns the rules into something that can be run
against synthetic workspace data, synthetic local state and fake vaults, so
that the tests can show where the rules are complete, where they conflict, and
where the ADR does not say what happens. Rules that this model found and the
maintainer then added to ADR 0004 on 2026-12-02 are marked DECIDED. The README
lists them.

Everything that leaves this model for a server is an `Attempt`. The fake
vaults count every read of a secret, so a test can show that nothing was read
before a person was asked.
"""

from __future__ import annotations

import copy
import json
from dataclasses import dataclass, field
from pathlib import Path

METHODS = ("password", "key", "certificate", "kerberos")
# Kerberos and certificates stay off until their own tests pass (ADR 0004).
METHODS_ON = ("password", "key")
# Modes that never use emergency access.
NO_EMERGENCY_MODES = ("reconnect", "background", "connector", "delegation", "read-grant")
MODES = ("interactive", "plan", *NO_EMERGENCY_MODES)


# --------------------------------------------------------------------------
# Vaults and the agent


class FakeVault:
    """A vault with items by reference. Counts every secret that is read."""

    def __init__(self, name: str, items: dict[str, dict]) -> None:
        self.name = name
        self.items = items
        self.locked = False
        self.reads: list[str] = []
        self.lookups: list[str] = []

    def state(self, ref: str) -> str:
        if self.locked:
            return "locked"
        item = self.items.get(ref)
        if item is None:
            return "missing"
        if item.get("deleted"):
            return "deleted"
        return "ok"

    def username(self, ref: str) -> str | None:
        """Item metadata, never a secret. Needs an unlocked vault."""
        if self.state(ref) != "ok":
            raise RuntimeError("item metadata needs an unlocked vault and a present item")
        self.lookups.append(ref)
        return self.items[ref].get("username")

    def read(self, ref: str) -> str:
        if self.state(ref) != "ok":
            raise RuntimeError("a secret is read only from an unlocked vault, and only if present")
        self.reads.append(ref)
        return self.items[ref]["password"]


def ref_key(ref: dict) -> str:
    """A stable text form of a secret or key reference."""
    p = ref["provider"]
    if p == "keepass":
        return f"keepass:{ref['database']}:{ref['entry']}:{ref.get('field', 'Password')}"
    if p == "vaultwarden":
        return f"vaultwarden:{ref['item']}:{ref.get('field', 'password')}"
    if p == "local":
        return f"local:{ref['slot']}"
    if p == "ssh-agent":
        return f"ssh-agent:{ref['fingerprint']}"
    raise ValueError(p)


# --------------------------------------------------------------------------
# Logins


@dataclass(frozen=True)
class Login:
    """One account and one method. `origin` names the single login that every
    part came from; parts of two logins are never combined."""

    origin: str
    user: str
    method: str
    key: str | None = None  # a key fingerprint
    secret: str | None = None  # a secret reference, for a password login
    sudo: str | None = None  # the account's password for sudo, if any
    slot: str | None = None  # the local slot that this login was mapped from
    slot_target: str | None = None  # what the slot points to now


@dataclass(frozen=True)
class Attempt:
    """What is sent to the server: one user name and one method."""

    user: str
    method: str
    key: str | None
    password: str | None
    origin: str


@dataclass
class Outcome:
    kind: str  # attempt, ask, confirm-emergency, picker, unlock, refused, connected
    reason: str = ""
    login: Login | None = None
    binding: dict | None = None
    attempt: Attempt | None = None
    shows: dict | None = None
    prefill: dict | None = None


@dataclass
class Local:
    """One person's local state. Nothing here comes from shared data."""

    person: str
    slots: dict[str, dict]
    space_defaults: dict[str, dict] = field(default_factory=dict)
    resource_defaults: dict[str, dict] = field(default_factory=dict)
    choices: dict[str, Login] = field(default_factory=dict)
    bindings: list[dict] = field(default_factory=list)
    emergency_accounts: list[dict] = field(default_factory=list)
    emergency_seen: set[str] = field(default_factory=set)
    needs_rechoice: list[dict] = field(default_factory=list)
    mode: str = "git"
    location: str = "/synthetic/workspaces/team"


def load_json(path: Path) -> dict:
    return json.loads(path.read_text())


# --------------------------------------------------------------------------
# Workspace data


ALLOWED_LOGIN_KEYS = {"account", "slot", "method", "user", "secret", "key"}
ALLOWED_ACCESS_KEYS = {"id", "protocol", "port", "host", "login", "route", "identity", "emergency", "label"}


class Workspace:
    """Synthetic shared data: spaces, locations and resources with access
    entries. It can hold no binding, approval or choice."""

    def __init__(self, data: dict) -> None:
        self.data = data
        self.check()

    def check(self) -> None:
        for r in self.data["resources"]:
            for a in r["access"]:
                extra = set(a) - ALLOWED_ACCESS_KEYS
                if extra:
                    raise ValueError(f"unknown field in access entry: {sorted(extra)}")
                if "login" in a and set(a["login"]) - ALLOWED_LOGIN_KEYS:
                    raise ValueError("unknown field in login")
                if a.get("emergency") and "login" not in a:
                    raise ValueError("emergency access needs its own login")

    @property
    def id(self) -> str:
        return self.data["id"]

    def resource(self, rid: str) -> dict:
        return next(r for r in self.data["resources"] if r["id"] == rid)

    def access(self, rid: str, aid: str) -> dict:
        return next(a for a in self.resource(rid)["access"] if a["id"] == aid)

    def location(self, lid: str | None) -> dict | None:
        return next((x for x in self.data.get("locations", []) if x["id"] == lid), None)

    def space(self, sid: str) -> dict:
        return next(s for s in self.data["spaces"] if s["id"] == sid)

    def suggestion(self, rid: str, aid: str) -> tuple[dict | None, str]:
        """The nearest login, as a whole: access, location, space. Web and
        emergency entries never inherit one."""
        r = self.resource(rid)
        a = self.access(rid, aid)
        if "login" in a:
            return a["login"], f"access:{rid}/{aid}"
        if a["protocol"] == "web" or a.get("emergency"):
            return None, ""
        loc = self.location(r.get("location"))
        if loc and "login" in loc.get("defaults", {}).get(a["protocol"], {}):
            return loc["defaults"][a["protocol"]]["login"], f"location:{loc['id']}"
        sp = self.space(r["space"])
        if "login" in sp.get("defaults", {}).get(a["protocol"], {}):
            return sp["defaults"][a["protocol"]]["login"], f"space:{sp['id']}"
        return None, ""


# --------------------------------------------------------------------------
# The engine


class Engine:
    def __init__(self, ws: Workspace, local: Local, vaults: dict[str, FakeVault], agent: set[str]) -> None:
        self.ws = ws
        self.local = local
        self.vaults = vaults
        self.agent = agent
        self.stopped: set[str] = set()  # access entries stopped after a rejection
        self.typed: dict[str, str] = {}  # connection -> typed password, memory only
        self.sent: list[Attempt] = []

    # -- vault helpers

    def vault_for(self, ref: str) -> FakeVault | None:
        if ref.startswith("keepass:"):
            return self.vaults.get("keepass:" + ref.split(":")[1])
        if ref.startswith("vaultwarden:"):
            return self.vaults.get("vaultwarden")
        return None

    def secret_state(self, ref: str) -> str:
        v = self.vault_for(ref)
        if v is None:
            return "missing"
        return v.state(ref)

    # -- turning a suggestion or a local default into one login

    def map_slot_key(self, slot: str) -> str | None:
        s = self.local.slots.get(slot)
        return s.get("key") if s else None

    def from_suggestion(self, s: dict, origin: str, rid: str) -> Login | Outcome:
        if s["account"] == "personal":
            slot = self.local.slots.get(s["slot"])
            if slot is None or "user" not in slot:
                return Outcome("picker", f"the slot {s['slot']!r} is not mapped on this computer")
            override = slot.get("per_resource", {}).get(rid, {})
            methods = slot.get("methods", {})
            method = s.get("method") or override.get("preferred") or slot.get("preferred")
            if s.get("method") and s["method"] not in methods:
                return Outcome("picker", f"shared data names {s['method']!r}, which this slot does not have")
            if method is None:
                method = "key" if "key" in methods else "password" if "password" in methods else None
            if method is None:
                return Outcome("picker", "the slot has no method")
            m = methods[method]
            target = ref_key(m["secret"]) if "secret" in m else m.get("key")
            return Login(
                origin=origin,
                user=slot["user"],
                method=method,
                key=m.get("key"),
                secret=ref_key(m["secret"]) if "secret" in m else None,
                sudo=ref_key(slot["sudo"]) if "sudo" in slot else None,
                slot=s["slot"],
                slot_target=target,
            )
        # A shared account.
        user = s.get("user")
        secret = ref_key(s["secret"]) if "secret" in s else None
        if "key" in s:
            kref = s["key"]
            if kref["provider"] == "local":
                fp = self.map_slot_key(kref["slot"])
                if fp is None:
                    return Outcome("picker", f"the key slot {kref['slot']!r} is not mapped on this computer")
                return Login(origin, user, "key", key=fp, sudo=secret, slot=kref["slot"], slot_target=fp)
            return Login(origin, user, "key", key=kref["fingerprint"], sudo=secret)
        if secret is None:
            # DECIDED (2026-12-02): a shared login with only a user name has no method.
            # Auto never adds the person's own key or password to it.
            return Outcome("picker", "the shared login has a user name but no secret or key", prefill={"user": user})
        state = self.secret_state(secret)
        if state != "ok":
            return Outcome("unlock" if state == "locked" else "picker", f"the vault item is {state}")
        item_user = self.vault_for(secret).username(secret)
        if user is None:
            if not item_user:
                return Outcome("picker", "no user name in shared data or in the vault item")
            user = item_user
        elif item_user and item_user != user:
            # DECIDED (2026-12-02): a different user name in the item means that the
            # secret may belong to another account. Stop instead of combining.
            return Outcome("picker", "the vault item's user name differs from the shared login's")
        return Login(origin, user, "password", secret=secret, sudo=secret)

    def from_local_default(self, rid: str, space: str) -> Login | None:
        d = self.local.resource_defaults.get(rid) or self.local.space_defaults.get(space)
        if not d:
            return None
        return Login(
            origin=f"local-default:{rid if rid in self.local.resource_defaults else space}",
            user=d["user"],
            method=d["method"],
            key=d.get("key"),
            secret=ref_key(d["secret"]) if "secret" in d else None,
        )

    # -- binding

    def binding(self, rid: str, aid: str, login: Login, purpose: str = "login") -> dict:
        r = self.ws.resource(rid)
        a = self.ws.access(rid, aid)
        return {
            "workspace": self.ws.id,
            "workspace_mode": self.local.mode,
            "workspace_location": self.local.location,
            "resource": rid,
            "access": aid,
            "protocol": a["protocol"],
            "address": a.get("host", r["address"]),
            "port": a.get("port", 22),
            "route": a.get("route"),
            "peer": r.get("peer"),
            "account": login.user,
            "identity": a.get("identity", {}).get("ssh") or r.get("identity"),
            "method": login.method,
            "secret": (login.sudo if purpose == "sudo" else login.secret) or login.key,
            "slot": login.slot,
            "slot_target": login.slot_target,
            "purpose": purpose,
            "emergency": self.is_emergency(rid, aid, login),
        }

    def bound(self, b: dict) -> bool:
        return b in self.local.bindings

    def confirm(self, b: dict) -> None:
        """A person confirms a binding in the native UI."""
        self.local.bindings.append(copy.deepcopy(b))

    # -- emergency

    def account_id(self, rid: str, login: Login) -> dict:
        return {"resource": rid, "user": login.user, "ref": login.secret or login.key}

    def is_emergency(self, rid: str, aid: str, login: Login | None = None) -> bool:
        if self.ws.access(rid, aid).get("emergency"):
            return True
        if f"{rid}/{aid}" in self.local.emergency_seen:
            return True
        return bool(login) and self.account_id(rid, login) in self.local.emergency_accounts

    def remember_marks(self) -> None:
        """Each computer remembers every mark it has seen."""
        for r in self.ws.data["resources"]:
            for a in r["access"]:
                if a.get("emergency"):
                    self.local.emergency_seen.add(f"{r['id']}/{a['id']}")
                    s, origin = self.ws.suggestion(r["id"], a["id"])
                    login = self.from_suggestion(s, origin, r["id"])
                    if isinstance(login, Login):
                        acc = self.account_id(r["id"], login)
                        if acc not in self.local.emergency_accounts:
                            self.local.emergency_accounts.append(acc)

    def confirm_mark_removed(self, rid: str, aid: str) -> None:
        """A person confirms locally that shared data removed a mark. The
        login still needs to be chosen again before auto uses it."""
        self.local.emergency_seen.discard(f"{rid}/{aid}")
        s, origin = self.ws.suggestion(rid, aid)
        login = self.from_suggestion(s, origin, rid) if s else None
        if isinstance(login, Login):
            acc = self.account_id(rid, login)
            if acc in self.local.emergency_accounts:
                self.local.emergency_accounts.remove(acc)
                self.local.needs_rechoice.append(acc)

    # -- connecting

    def candidates(self, rid: str, aid: str) -> tuple[str, Login | Outcome] | None:
        """Auto uses the first of these that exists, and never the next one."""
        key = f"{rid}/{aid}"
        if key in self.local.choices:
            return "choice", self.local.choices[key]
        s, origin = self.ws.suggestion(rid, aid)
        if s is not None:
            return "suggestion", self.from_suggestion(s, origin, rid)
        a = self.ws.access(rid, aid)
        if a["protocol"] == "ssh":
            d = self.from_local_default(rid, self.ws.resource(rid)["space"])
            if d:
                return "local-default", d
        return None

    def connect(
        self,
        rid: str,
        aid: str,
        server,
        mode: str = "interactive",
        picked: Login | None = None,
        confirm_emergency: bool = False,
        plan_shows_emergency: bool = False,
        connection: str = "c1",
    ) -> Outcome:
        """One connection: choose a login, check its binding, read the secret
        only if needed, and make exactly one attempt."""
        if mode not in MODES:
            raise ValueError(mode)
        key = f"{rid}/{aid}"
        if picked is None:
            if key in self.stopped:
                return Outcome("picker", "stopped after a rejected login; a person must choose or try again")
            if self.is_emergency(rid, aid):
                return Outcome("refused", "emergency access is never used automatically")
            c = self.candidates(rid, aid)
            if c is None:
                return Outcome("picker", "auto has nothing to use")
            source, login = c
            if isinstance(login, Outcome):
                return login
            if self.account_id(rid, login) in self.local.needs_rechoice:
                return Outcome("picker", "a former emergency login: a person must choose it again")
        else:
            login = picked
            source = "picker"
        if login.method not in METHODS_ON:
            return Outcome("picker", f"{login.method} is off until its tests pass", login=login)
        emergency = self.is_emergency(rid, aid, login)
        if emergency:
            if picked is None or mode in NO_EMERGENCY_MODES:
                return Outcome("refused", "emergency access is never used automatically", login=login)
            if mode == "plan" and not plan_shows_emergency:
                return Outcome("refused", "the plan's screen does not show the emergency account", login=login)
            if mode == "interactive" and not confirm_emergency:
                return Outcome(
                    "confirm-emergency",
                    "each new connection is confirmed",
                    login=login,
                    shows={"target": self.ws.resource(rid)["address"], "account": login.user, "emergency": True},
                )
        if login.method == "key" and login.key not in self.agent:
            return Outcome("picker", "the key is not in the agent", login=login)
        if login.method == "password" and login.origin != "manual":
            state = self.secret_state(login.secret)
            if state != "ok":
                return Outcome("unlock" if state == "locked" else "picker", f"the vault item is {state}", login=login)
        b = self.binding(rid, aid, login)
        typed = login.origin == "manual" and login.method == "password"
        if not typed and not self.bound(b):
            return Outcome("ask", "first use, or a bound field changed", login=login, binding=b)
        if typed and connection not in self.typed:
            return Outcome("ask", "type the password", login=login, binding=b)
        password = None
        if login.method == "password":
            password = self.typed[connection] if typed else self.vault_for(login.secret).read(login.secret)
        attempt = Attempt(
            login.user, login.method, login.key if login.method == "key" else None, password, login.origin
        )
        self.sent.append(attempt)
        if not server(attempt):
            self.stopped.add(key)
            return Outcome("picker", "the server rejected the login; one attempt only", login=login, attempt=attempt)
        self.stopped.discard(key)
        if source == "picker" and login.origin.startswith("remember:") and not emergency:
            self.local.choices[key] = login
        return Outcome("connected", source, login=login, attempt=attempt)

    def pick(self, rid: str, aid: str, login: Login, remember: bool) -> Login:
        """The picker. A remembered choice is for this access entry only, and
        never for emergency access."""
        if remember and self.is_emergency(rid, aid, login):
            remember = False
        origin = ("remember:" if remember else "once:") + login.origin
        acc = self.account_id(rid, login)
        if acc in self.local.needs_rechoice:
            self.local.needs_rechoice.remove(acc)
        return Login(
            origin, login.user, login.method, login.key, login.secret, login.sudo, login.slot, login.slot_target
        )

    def manual(self, user: str, connection: str, password: str | None = None, key: str | None = None) -> Login:
        """Manual entry: a typed user name and a typed password or a key. The
        password stays in memory for this connection only."""
        if password is not None:
            self.typed[connection] = password
            return Login("manual", user, "password")
        return Login("manual", user, "key", key=key)

    def disconnect(self, connection: str) -> None:
        self.typed.pop(connection, None)

    def lock(self) -> None:
        self.typed.clear()
