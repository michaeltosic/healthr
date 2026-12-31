#!/usr/bin/env python3
"""healthr's home store: a second copy of the diary, and the door agents use. It holds no photo and no model
address, and the only thing it calls is the wake address the person gave an agent.

Which write wins: every record has a version, and a phone sends the version it last saw. A phone's write beats
anything agents wrote since. It loses to what another phone wrote since. A removed record comes back only from
the phone that removed it or saw the removal, and its id is kept after its content is deleted, so that an old
copy of the app cannot bring it back.

Keys, one-time codes, the request size guard and undo follow Katori by OpenVibes (MIT), see licenses/Katori-MIT.txt.
"""
import argparse
import asyncio
import contextlib
import dataclasses
import hashlib
import json
import logging
import os
import secrets
import sqlite3
import time
import zoneinfo
from pathlib import Path
from typing import Annotated, Literal
from urllib.parse import urlencode

from fastapi import Depends, FastAPI, Header, HTTPException
from pydantic import BaseModel, Field
from starlette.responses import JSONResponse

import healthr_agents

DAY = 24 * 60 * 60
KEEP = 30 * DAY  # how long a removal or a change can be undone, and how long its data lives
CODE_LIFE = 15 * 60
MAX_BODY = 8 * 1024 * 1024
RIGHTS = ("read", "comment", "correct", "add_blocks", "health", "goals", "advice", "insights")
# Makers that are agents; the app and the tools write the same form.
AGENT_ID = "A9E00000-0000-4000-8000-"
# No right gives photos: the store holds none.
NEW_AGENT = ("read", "comment", "correct", "add_blocks")

SCHEMA = """
CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
-- rights NULL is a phone, which is the person. wake_secret signs wake requests, so it cannot be a fingerprint.
CREATE TABLE IF NOT EXISTS keys(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, hash TEXT UNIQUE NOT NULL,
    created REAL NOT NULL, rights TEXT, wake TEXT, wake_secret TEXT, off INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS codes(hash TEXT PRIMARY KEY, expires REAL NOT NULL);
-- n is the order records first arrived in, which a restore gives back.
-- version is the number of the record's newest change. person and pkey are the version and key of the newest
-- phone write; corrected says a phone changed it after adding it; agent is the key id when an agent wrote last.
CREATE TABLE IF NOT EXISTS records(n INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, id TEXT NOT NULL,
    data TEXT NOT NULL, deleted REAL, version INTEGER NOT NULL DEFAULT 0, person INTEGER NOT NULL DEFAULT 0,
    pkey INTEGER, corrected INTEGER NOT NULL DEFAULT 0, agent INTEGER, by TEXT, UNIQUE(kind, id));
-- What is left of a removed record once its content is deleted.
CREATE TABLE IF NOT EXISTS gone(kind TEXT NOT NULL, id TEXT NOT NULL, version INTEGER NOT NULL, PRIMARY KEY(kind, id));
-- before and after are a record's data, NULL where it did not exist or was removed. counted is a phone filling
-- in numbers, which leaves the change before it the one to undo.
CREATE TABLE IF NOT EXISTS changes(n INTEGER PRIMARY KEY AUTOINCREMENT,
    record INTEGER NOT NULL REFERENCES records(n) ON DELETE CASCADE,
    before TEXT, after TEXT, maker TEXT NOT NULL, at REAL NOT NULL, agent INTEGER, undone INTEGER NOT NULL DEFAULT 0,
    counted INTEGER NOT NULL DEFAULT 0);
"""
# Columns a database made before agents lacks.
ADDED = {"keys": ("rights TEXT", "wake TEXT", "wake_secret TEXT", "off INTEGER NOT NULL DEFAULT 0"),
         "records": ("version INTEGER NOT NULL DEFAULT 0", "person INTEGER NOT NULL DEFAULT 0", "pkey INTEGER",
                     "corrected INTEGER NOT NULL DEFAULT 0", "agent INTEGER", "by TEXT"),
         "changes": ("agent INTEGER", "undone INTEGER NOT NULL DEFAULT 0", "counted INTEGER NOT NULL DEFAULT 0")}


# Whether nothing but a phone's counting changed the record since change c.
NEWEST = "NOT EXISTS(SELECT 1 FROM changes l WHERE l.record=c.record AND l.n>c.n AND NOT l.counted)"


def _hash(value):
    return hashlib.sha256(value.encode()).hexdigest()


@dataclasses.dataclass(frozen=True)
class Key:
    id: int
    name: str
    rights: frozenset | None
    wake: str | None = None
    on: bool = True

    @property
    def phone(self):
        return self.rights is None

    @property
    def maker(self):
        return f"{self.name} #{self.id}"


def _canonical(data):
    return json.dumps(data, sort_keys=True, separators=(",", ":"), allow_nan=False)


def _agent_of(maker):
    """The key id in an agent's maker id, else None."""
    return int(maker[len(AGENT_ID):], 16) if maker.startswith(AGENT_ID) else None


def _already_corrected(kind, rid, data):
    """Whether a record that arrives new already holds the person's correction: a meal changed by the person after
    it was logged, or a first block that is no longer as Home first shows it."""
    held = json.loads(data)
    if kind == "blocks":
        return rid in healthr_agents.FIRST_HOME and held != healthr_agents.FIRST_HOME[rid]
    return kind == "entries" and any(_agent_of(v.get("makerID", "")) is None for v in (held.get("meal") or [])[1:])


def _same(one, other):
    """Equal as JSON, however each side wrote its numbers."""
    return (one is None) == (other is None) and (one is None or json.loads(one) == json.loads(other))


class Store:
    newest = NEWEST

    def __init__(self, folder, clock=time.time):
        folder = Path(folder)
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.file, self.clock = folder / "store.sqlite", clock
        self.file.touch(mode=0o600)
        with self._open() as db:
            db.executescript(SCHEMA)
            self._upgrade(db)
            db.execute("INSERT OR IGNORE INTO meta VALUES('store', ?)", (secrets.token_hex(16),))
            self.id = db.execute("SELECT value FROM meta WHERE key='store'").fetchone()[0]

    def _upgrade(self, db):
        # One transaction, so that columns never appear without the marks that go with them.
        db.execute("BEGIN IMMEDIATE")
        unmarked = "corrected" not in {row[1] for row in db.execute("PRAGMA table_info(records)")}
        for table, columns in ADDED.items():
            have = {row[1] for row in db.execute(f"PRAGMA table_info({table})")}
            for column in columns:
                if column.split()[0] not in have:
                    db.execute(f"ALTER TABLE {table} ADD COLUMN {column}")
        # Every record needs a version above 0. n is never above the newest change, so a mark stays ahead.
        db.execute("UPDATE records SET version=n WHERE version=0")
        if unmarked:
            for n, kind, rid, data in db.execute("SELECT n, kind, id, data FROM records").fetchall():
                if _already_corrected(kind, rid, data):
                    db.execute("UPDATE records SET corrected=1 WHERE n=?", (n,))
        db.execute("COMMIT")

    @contextlib.contextmanager
    def _open(self):
        db = sqlite3.connect(self.file, isolation_level=None, timeout=10)
        try:
            db.execute("PRAGMA foreign_keys=ON")
            # Deleted rows are overwritten, not only unlinked.
            db.execute("PRAGMA secure_delete=ON")
            yield db
        finally:
            db.close()

    @contextlib.contextmanager
    def _tx(self):
        with self._open() as db:
            db.execute("BEGIN IMMEDIATE")
            try:
                yield db
            except BaseException:
                db.execute("ROLLBACK")
                raise
            db.execute("COMMIT")

    def new_code(self):
        code = secrets.token_urlsafe(24)
        with self._tx() as db:
            db.execute("INSERT INTO codes VALUES(?, ?)", (_hash(code), self.clock() + CODE_LIFE))
        return code

    def pair(self, code, name):
        """A new key for a code that is unused and not expired, else None. Only the key's hash is kept."""
        with self._tx() as db:
            used = db.execute("DELETE FROM codes WHERE hash=? AND expires>?", (_hash(code), self.clock())).rowcount
            if not used:
                return None
            key = secrets.token_urlsafe(32)
            db.execute("INSERT INTO keys(name, hash, created) VALUES(?, ?, ?)", (name, _hash(key), self.clock()))
        return key

    def add_agent(self, name, wake=None):
        """The new key and, with a wake address, the secret that signs wake requests. Neither is shown again."""
        key = "hra_" + secrets.token_urlsafe(32)
        secret = secrets.token_urlsafe(32) if wake else None
        with self._tx() as db:
            db.execute("INSERT INTO keys(name, hash, created, rights, wake, wake_secret) VALUES(?, ?, ?, ?, ?, ?)",
                       (name, _hash(key), self.clock(), json.dumps(NEW_AGENT), wake, secret))
        return key, secret

    def who(self, key):
        with self._open() as db:
            row = db.execute("SELECT id, name, rights, wake FROM keys WHERE hash=? AND NOT off",
                             (_hash(key),)).fetchone()
        return Key(row[0], row[1], None if row[2] is None else frozenset(json.loads(row[2])), row[3]) if row else None

    def agents(self):
        with self._open() as db:
            rows = db.execute("SELECT id, name, rights, wake, wake_secret, off FROM keys WHERE rights IS NOT NULL"
                              " ORDER BY id")
            return [(Key(i, name, frozenset(json.loads(rights)), wake, not off), secret)
                    for i, name, rights, wake, secret, off in rows]

    def switch(self, key_id, right, on):
        """One switch of one agent, so that two set quickly never undo each other. `connected` refuses every
        action while it is off and keeps the key, so that the same agent can be let in again."""
        with self._tx() as db:
            row = db.execute("SELECT rights FROM keys WHERE id=? AND rights IS NOT NULL", (key_id,)).fetchone()
            if not row:
                return False
            if right == "connected":
                db.execute("UPDATE keys SET off=? WHERE id=?", (not on, key_id))
            else:
                held = set(json.loads(row[0]))
                held = held | {right} if on else held - {right}
                db.execute("UPDATE keys SET rights=? WHERE id=?",
                           (json.dumps([r for r in RIGHTS if r in held]), key_id))
            return True

    def keys(self):
        with self._open() as db:
            return db.execute("SELECT id, name, created, rights IS NOT NULL FROM keys ORDER BY id").fetchall()

    def revoke(self, key_id):
        with self._tx() as db:
            return db.execute("DELETE FROM keys WHERE id=?", (key_id,)).rowcount > 0

    def time_zone(self, name=None):
        """The zone of the newest phone, in which days begin and end."""
        if name is not None:
            with contextlib.suppress(ValueError, zoneinfo.ZoneInfoNotFoundError):
                zoneinfo.ZoneInfo(name)
                with self._tx() as db:
                    db.execute("INSERT INTO meta VALUES('tz', ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                               (name,))
        with self._open() as db:
            row = db.execute("SELECT value FROM meta WHERE key='tz'").fetchone()
        return zoneinfo.ZoneInfo(row[0] if row else "UTC")

    def records(self, since=0):
        """What changed after the mark `since`: live records, then removed ones without their content."""
        with self._open() as db:
            db.execute("BEGIN")
            mark = self._mark(db)
            rows = db.execute("SELECT kind, id, data, version, by, deleted, agent, corrected FROM records"
                              " WHERE version>? ORDER BY n", (since,)).fetchall()
            gone = db.execute("SELECT kind, id, version FROM gone WHERE version>?", (since,)).fetchall()
            db.execute("COMMIT")
        live = [{"kind": k, "id": i, "data": json.loads(d), "version": v, "by": by, "corrected": bool(c)}
                for k, i, d, v, by, deleted, _, c in rows if deleted is None]
        removed = [{"kind": k, "id": i, "data": json.loads(d), "version": v, "by": by}
                   for k, i, d, v, by, deleted, _, _ in rows if deleted is not None]
        removed += [{"kind": k, "id": i, "data": None, "version": v, "by": None} for k, i, v in gone]
        return {"mark": mark, "records": live, "removed": removed}

    def record(self, kind, rid, db=None):
        """(data, version, corrected) of a live record, else None."""
        with self._open() if db is None else contextlib.nullcontext(db) as db:
            row = db.execute("SELECT data, version, corrected FROM records WHERE kind=? AND id=? AND deleted IS NULL",
                             (kind, rid)).fetchone()
        return (json.loads(row[0]), row[1], bool(row[2])) if row else None

    def _mark(self, db):
        row = db.execute("SELECT seq FROM sqlite_sequence WHERE name='changes'").fetchone()
        return row[0] if row else 0

    def write(self, key, records):
        """A phone's records, all or nothing. Sending the same again changes nothing, so a lost answer is safe
        to repeat. `data` None removes; `removed` is when the person did that, so that time offline counts
        towards KEEP. A record this phone may not replace is returned in `kept` as the store holds it."""
        changes, versions, kept, kinds = [], {}, [], set()
        with self._tx() as db:
            for item in records:
                kind, rid, base = item["kind"], item["id"], item.get("base") or 0
                data = None if item.get("data") is None else _canonical(item["data"])
                gone = db.execute("SELECT version FROM gone WHERE kind=? AND id=?", (kind, rid)).fetchone()
                row = db.execute("SELECT data, deleted, version, person, pkey, agent FROM records"
                                 " WHERE kind=? AND id=?", (kind, rid)).fetchone()
                if gone:
                    if data is None:
                        continue
                    # Health numbers carry no version: Apple Health says again what a day holds.
                    if kind != "health" and base < gone[0]:
                        kept.append({"kind": kind, "id": rid, "version": gone[0], "data": None})
                        continue
                    db.execute("DELETE FROM gone WHERE kind=? AND id=?", (kind, rid))
                current = row[0] if row and row[1] is None else None
                if _same(data, current):
                    if row:
                        versions[f"{kind}/{rid}"] = row[2]
                        if data is None and row[5] is not None:
                            # The person removed it too, so an agent's removal is now theirs.
                            db.execute("UPDATE records SET agent=NULL, pkey=?, person=version WHERE kind=? AND id=?",
                                       (key.id, kind, rid))
                    continue
                if item.get("counted"):
                    # No row: the store was put back from an older backup, and refusing would remove the meal.
                    allowed = row is None or base == row[2]
                elif row is None or kind == "health" or row[4] == key.id:
                    allowed = True
                elif current is None and row[5] is None:
                    allowed = base >= row[2]
                else:
                    allowed = base >= row[3]
                if not allowed:
                    held = None if current is None else json.loads(current)
                    kept.append({"kind": kind, "id": rid, "version": row[2] if row else 0, "data": held})
                    continue
                change = self._set(db, key, kind, rid, data, item.get("removed"), counted=item.get("counted", False))
                if change:
                    changes.append(change)
                    kinds.add(kind)
                    versions[f"{kind}/{rid}"] = change
        self.sweep()
        return {"changes": changes, "versions": versions, "kept": kept}, kinds

    def _set(self, db, key, kind, rid, data, removed=None, counted=False):
        """Writes one record as `key` and returns the change's number. `counted` is a phone filling in the numbers
        of foods from its table: the meal stays the writer's, so it is neither a correction nor the person's word."""
        now = self.clock()
        row = db.execute("SELECT n, data, deleted FROM records WHERE kind=? AND id=?", (kind, rid)).fetchone()
        before = row[1] if row and row[2] is None else None
        if _same(data, before):
            return None
        if row is None:
            # A card an agent writes again under its own id, after its removal was swept, is not gone any more.
            db.execute("DELETE FROM gone WHERE kind=? AND id=?", (kind, rid))
            record = db.execute("INSERT INTO records(kind, id, data) VALUES(?, ?, ?)", (kind, rid, data)).lastrowid
        else:
            record = row[0]
            if data is None:
                db.execute("UPDATE records SET deleted=? WHERE n=?", (min(removed or now, now), record))
            else:
                db.execute("UPDATE records SET data=?, deleted=NULL WHERE n=?", (data, record))
        agent = None if key.phone else key.id
        change = db.execute("INSERT INTO changes(record, before, after, maker, at, agent, counted)"
                            " VALUES(?, ?, ?, ?, ?, ?, ?)",
                            (record, before, data, key.maker, now, agent, counted)).lastrowid
        db.execute("UPDATE records SET version=? WHERE n=?", (change, record))
        if not counted:
            db.execute("UPDATE records SET agent=?, by=? WHERE n=?", (agent, key.name, record))
            if key.phone:
                corrected = data is not None and (before is not None or
                                                  (row is None and _already_corrected(kind, rid, data)))
                db.execute("UPDATE records SET person=version, pkey=?, corrected=corrected OR ? WHERE n=?",
                           (key.id, corrected, record))
        elif row is None:
            # Counting a meal the store lost leaves its maker the one the meal names.
            last = (json.loads(data).get("meal") or [{}])[-1]
            db.execute("UPDATE records SET agent=?, by=? WHERE n=?",
                       (_agent_of(last.get("makerID", "")), last.get("by"), record))
        return change

    def agent_write(self, db, key, kind, rid, data):
        return self._set(db, key, kind, rid, None if data is None else _canonical(data))

    def seed(self, db, kind, rid, data):
        """Stores a first block as Home shows it, before an agent changes it. It is nobody's change, so it is not
        listed and cannot be undone, and undoing the agent's change brings it back."""
        data = _canonical(data)
        record = db.execute("INSERT INTO records(kind, id, data) VALUES(?, ?, ?)", (kind, rid, data)).lastrowid
        change = db.execute("INSERT INTO changes(record, after, maker, at) VALUES(?, ?, 'healthr', ?)",
                            (record, data, self.clock())).lastrowid
        db.execute("UPDATE records SET version=? WHERE n=?", (change, record))

    def undo(self, key, change):
        """Puts back what a change replaced, unless something newer changed the record. A phone may undo its own
        changes and any agent's; an agent only its own."""
        with self._tx() as db:
            row = db.execute(
                f"SELECT r.n, r.kind, r.id, {NEWEST}, c.before, c.agent FROM changes c JOIN records r ON r.n=c.record"
                " WHERE c.n=? AND c.at>? AND (c.agent=? OR (? AND (c.maker=? OR c.agent IS NOT NULL)))",
                (change, self.clock() - KEEP, None if key.phone else key.id, key.phone, key.maker)).fetchone()
            if not row or not row[3]:
                return None
            record, kind, rid, _, before, agent = row
            done = self._set(db, key, kind, rid, before)
            if done:
                db.execute("UPDATE changes SET undone=1 WHERE n=?", (change,))
                if key.phone and agent is not None:
                    # Taking an agent's change back is the person's correction, and it stays.
                    db.execute("UPDATE records SET corrected=1 WHERE n=?", (record,))
            return done

    def sweep(self):
        """Ends the undo of everything older than KEEP. A removed record takes its whole history with it and
        leaves only its id. Comments and cards about a removed meal go with it."""
        old = self.clock() - KEEP
        with self._tx() as db:
            db.execute("UPDATE records SET deleted=? WHERE deleted IS NULL AND kind IN ('events', 'cards') AND "
                       "json_extract(data, '$.entryID') IN (SELECT id FROM records WHERE kind='entries' AND deleted<=?)",
                       (old, old))
            db.execute("INSERT OR REPLACE INTO gone SELECT kind, id, version FROM records WHERE deleted<=?", (old,))
            db.execute("DELETE FROM records WHERE deleted<=?", (old,))
            db.execute("DELETE FROM changes WHERE at<=?", (old,))
            db.execute("DELETE FROM codes WHERE expires<=?", (self.clock(),))


class Pair(BaseModel):
    code: str = Field(max_length=200)
    name: str = Field(min_length=1, max_length=80)


class Record(BaseModel):
    kind: Literal["areas", "entries", "events", "blocks", "cards", "goals", "memory", "health"]
    id: str = Field(pattern=r"^[A-Za-z0-9-]{1,64}$")
    data: dict | None
    removed: float | None = Field(default=None, gt=0, allow_inf_nan=False)
    base: int | None = Field(default=None, ge=0)
    counted: bool = False


class Records(BaseModel):
    records: list[Record] = Field(max_length=500)


class NewAgent(BaseModel):
    name: str = Field(min_length=1, max_length=40)
    wake: str | None = Field(default=None, max_length=300)


class Switch(BaseModel):
    right: Literal["connected", "read", "comment", "correct", "add_blocks", "health", "goals", "advice", "insights"]
    on: bool


class SizeGuard:
    """Refuses a large or unsized body before any of it is read."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] == "http" and scope["method"] in ("POST", "PUT", "PATCH"):
            headers = dict(scope["headers"])
            length = headers.get(b"content-length", b"")
            if b"transfer-encoding" in headers or (length and not length.isdigit()):
                return await JSONResponse({"detail": "Send a Content-Length."}, 411)(scope, receive, send)
            if int(length or 0) > MAX_BODY:
                return await JSONResponse({"detail": "That is too large."}, 413)(scope, receive, send)
        await self.app(scope, receive, send)


def create_app(store):
    door = healthr_agents.Door(store)

    @contextlib.asynccontextmanager
    async def lifespan(_):
        async def hourly():
            while True:
                try:
                    await asyncio.to_thread(store.sweep)
                except sqlite3.Error:
                    # A busy database must not end the removals for good.
                    logging.exception("Sweep failed; it runs again in an hour.")
                await asyncio.sleep(60 * 60)

        task = asyncio.create_task(hourly())
        async with door.mcp.run():
            yield
        task.cancel()

    app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
    app.add_middleware(SizeGuard)

    def phone(authorization: Annotated[str, Header()] = ""):
        scheme, _, secret = authorization.partition(" ")
        key = store.who(secret) if scheme == "Bearer" else None
        if not key:
            raise HTTPException(401, "This key is not known. Connect again with a new link.")
        if not key.phone:
            raise HTTPException(403, "This is an agent's key, and this is the phone's door. Use /mcp, or "
                                     "read GET /v1/agent/guide.")
        return key

    Phone = Annotated[Key, Depends(phone)]

    @app.post("/v1/pair")
    def pair(body: Pair):
        key = store.pair(body.code, body.name)
        if not key:
            raise HTTPException(403, "This code was used or has expired. Ask the store for a new link.")
        return {"key": key, "store": store.id}

    @app.get("/v1/records")
    def records(_: Phone, since: int = -1):
        return {"store": store.id, **store.records(since)}

    @app.post("/v1/records")
    def write(body: Records, key: Phone, x_time_zone: Annotated[str | None, Header()] = None):
        if x_time_zone:
            store.time_zone(x_time_zone)
        done, kinds = store.write(key, [r.model_dump() for r in body.records])
        door.wake(kinds)
        return done

    @app.post("/v1/changes/{change}/undo")
    def undo(change: int, key: Phone):
        done = store.undo(key, change)
        if not done:
            raise HTTPException(409, "Only your own or an agent's change from the last 30 days can be undone, "
                                     "and only while nothing newer touched the same record.")
        door.wake({"entries"})
        return {"change": done}

    @app.get("/v1/agents")
    def agents(_: Phone):
        return door.overview()

    @app.post("/v1/agents")
    def add_agent(body: NewAgent, _: Phone):
        if body.wake and not healthr_agents.may_wake(body.wake):
            raise HTTPException(422, "A wake address must use https, or name this computer.")
        key, secret = store.add_agent(body.name, body.wake or None)
        return {"key": key, "wake_secret": secret}

    @app.post("/v1/agents/{key_id}")
    def switch(key_id: int, body: Switch, _: Phone):
        if not store.switch(key_id, body.right, body.on):
            raise HTTPException(404, "No agent has that number.")
        return {}

    door.add_routes(app)
    return app


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--data", default=os.environ.get("HEALTHR_STORE_DATA", Path.home() / ".healthr-store"),
                        help="folder of the store's database")
    commands = parser.add_subparsers(dest="command", required=True)
    serve = commands.add_parser("serve", help="answer phones and agents; put HTTPS in front for any other computer")
    serve.add_argument("--host", default="localhost")
    serve.add_argument("--port", type=int, default=8787)
    link = commands.add_parser("link", help="print a link that connects one phone, once")
    link.add_argument("--url", required=True, help="the address the phone reaches this store at")
    agent = commands.add_parser("agent", help="make a key for an agent and show it once")
    agent.add_argument("name")
    agent.add_argument("--wake", help="address to send a signed, empty request to when something new happens")
    commands.add_parser("keys", help="list phones and agents")
    commands.add_parser("revoke", help="switch off a key").add_argument("id", type=int)
    args = parser.parse_args(argv)
    store = Store(args.data)
    if args.command == "serve":
        import uvicorn
        uvicorn.run(create_app(store), host=args.host, port=args.port)
    elif args.command == "link":
        print("healthr://connect?" + urlencode({"url": args.url, "code": store.new_code()}))
    elif args.command == "agent":
        if args.wake and not healthr_agents.may_wake(args.wake):
            parser.error("a wake address must use https, or name this computer")
        key, secret = store.add_agent(args.name, args.wake)
        print("key", key)
        if secret:
            print("wake secret", secret)
    elif args.command == "keys":
        for key_id, name, created, is_agent in store.keys():
            day = time.strftime("%Y-%m-%d", time.localtime(created))
            print(key_id, name, "agent" if is_agent else "phone", day)
    elif not store.revoke(args.id):
        parser.error("no key has that number")


if __name__ == "__main__":
    main()
