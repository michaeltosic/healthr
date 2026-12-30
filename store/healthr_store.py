#!/usr/bin/env python3
"""healthr's home store: a second copy of the diary. It holds no photo, no model address and calls nothing.

Keys, one-time codes, the request size guard and undo follow Katori by OpenVibes (MIT), see licenses/Katori-MIT.txt.
"""
import argparse
import asyncio
import contextlib
import hashlib
import json
import logging
import os
import secrets
import sqlite3
import time
from pathlib import Path
from typing import Annotated, Literal
from urllib.parse import urlencode

from fastapi import Depends, FastAPI, Header, HTTPException
from pydantic import BaseModel, Field
from starlette.responses import JSONResponse

DAY = 24 * 60 * 60
KEEP = 30 * DAY  # how long a removal or a change can be undone, and how long its data lives
CODE_LIFE = 15 * 60
MAX_BODY = 8 * 1024 * 1024

SCHEMA = """
CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS keys(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, hash TEXT UNIQUE NOT NULL,
    created REAL NOT NULL);
CREATE TABLE IF NOT EXISTS codes(hash TEXT PRIMARY KEY, expires REAL NOT NULL);
-- n is the order records first arrived in, which a restore gives back.
CREATE TABLE IF NOT EXISTS records(n INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, id TEXT NOT NULL,
    data TEXT NOT NULL, deleted REAL, UNIQUE(kind, id));
-- before and after are a record's data, NULL where it did not exist or was removed.
CREATE TABLE IF NOT EXISTS changes(n INTEGER PRIMARY KEY AUTOINCREMENT,
    record INTEGER NOT NULL REFERENCES records(n) ON DELETE CASCADE,
    before TEXT, after TEXT, maker TEXT NOT NULL, at REAL NOT NULL);
"""


def _hash(value):
    return hashlib.sha256(value.encode()).hexdigest()


class Store:
    def __init__(self, folder, clock=time.time):
        folder = Path(folder)
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.file, self.clock = folder / "store.sqlite", clock
        self.file.touch(mode=0o600)
        with self._open() as db:
            db.executescript(SCHEMA)
            db.execute("INSERT OR IGNORE INTO meta VALUES('store', ?)", (secrets.token_hex(16),))
            self.id = db.execute("SELECT value FROM meta WHERE key='store'").fetchone()[0]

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

    def maker(self, key):
        with self._open() as db:
            row = db.execute("SELECT name, id FROM keys WHERE hash=?", (_hash(key),)).fetchone()
        return f"{row[0]} #{row[1]}" if row else None

    def keys(self):
        with self._open() as db:
            return db.execute("SELECT id, name, created FROM keys ORDER BY id").fetchall()

    def revoke(self, key_id):
        with self._tx() as db:
            return db.execute("DELETE FROM keys WHERE id=?", (key_id,)).rowcount > 0

    def records(self):
        with self._open() as db:
            rows = db.execute("SELECT kind, id, data FROM records WHERE deleted IS NULL ORDER BY n").fetchall()
        return [{"kind": kind, "id": rid, "data": json.loads(data)} for kind, rid, data in rows]

    def write(self, maker, records):
        """All or nothing. Sending the same again changes nothing, so a lost answer is safe to repeat.
        `data` None removes; `removed` is when the person did that, so that time offline counts towards KEEP."""
        with self._tx() as db:
            changes = []
            for item in records:
                data = item.get("data")
                if data is not None:
                    data = json.dumps(data, sort_keys=True, separators=(",", ":"), allow_nan=False)
                removed = item.get("removed")
                n = self._set(db, maker, item["kind"], item["id"], data, removed)
                if n:
                    changes.append(n)
        self.sweep()
        return changes

    def _set(self, db, maker, kind, rid, data, removed=None):
        now = self.clock()
        row = db.execute("SELECT n, data, deleted FROM records WHERE kind=? AND id=?", (kind, rid)).fetchone()
        before = row[1] if row and row[2] is None else None
        if data == before:
            return None
        if row is None:
            record = db.execute("INSERT INTO records(kind, id, data) VALUES(?, ?, ?)", (kind, rid, data)).lastrowid
        else:
            record = row[0]
            if data is None:
                db.execute("UPDATE records SET deleted=? WHERE n=?", (min(removed or now, now), record))
            else:
                db.execute("UPDATE records SET data=?, deleted=NULL WHERE n=?", (data, record))
        return db.execute("INSERT INTO changes(record, before, after, maker, at) VALUES(?, ?, ?, ?, ?)",
                          (record, before, data, maker, now)).lastrowid

    def undo(self, maker, change):
        """Puts back what a change of this maker replaced, unless something newer changed the record."""
        with self._tx() as db:
            row = db.execute(
                "SELECT r.kind, r.id, r.data, r.deleted, c.before, c.after FROM changes c JOIN records r ON r.n=c.record"
                " WHERE c.n=? AND c.maker=? AND c.at>?", (change, maker, self.clock() - KEEP)).fetchone()
            if not row:
                return None
            kind, rid, data, deleted, before, after = row
            if (None if deleted is not None else data) != after:
                return None
            return self._set(db, maker, kind, rid, before)

    def sweep(self):
        """Ends the undo of everything older than KEEP. A removed record takes its whole history with it."""
        old = self.clock() - KEEP
        with self._tx() as db:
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


class Records(BaseModel):
    records: list[Record] = Field(max_length=500)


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
        yield
        task.cancel()

    app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
    app.add_middleware(SizeGuard)

    def maker(authorization: Annotated[str, Header()] = ""):
        scheme, _, key = authorization.partition(" ")
        name = store.maker(key) if scheme == "Bearer" else None
        if not name:
            raise HTTPException(401, "This key is not known. Connect again with a new link.")
        return name

    Maker = Annotated[str, Depends(maker)]

    @app.post("/v1/pair")
    def pair(body: Pair):
        key = store.pair(body.code, body.name)
        if not key:
            raise HTTPException(403, "This code was used or has expired. Ask the store for a new link.")
        return {"key": key, "store": store.id}

    @app.get("/v1/records")
    def records(_: Maker):
        return {"store": store.id, "records": store.records()}

    @app.post("/v1/records")
    def write(body: Records, who: Maker):
        return {"changes": store.write(who, [r.model_dump() for r in body.records])}

    @app.post("/v1/changes/{change}/undo")
    def undo(change: int, who: Maker):
        done = store.undo(who, change)
        if not done:
            raise HTTPException(409, "Only your own change from the last 30 days can be undone, "
                                     "and only while nothing newer touched the same record.")
        return {"change": done}

    return app


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--data", default=os.environ.get("HEALTHR_STORE_DATA", Path.home() / ".healthr-store"),
                        help="folder of the store's database")
    commands = parser.add_subparsers(dest="command", required=True)
    serve = commands.add_parser("serve", help="answer phones; put HTTPS in front for any other computer")
    serve.add_argument("--host", default="localhost")
    serve.add_argument("--port", type=int, default=8787)
    link = commands.add_parser("link", help="print a link that connects one phone, once")
    link.add_argument("--url", required=True, help="the address the phone reaches this store at")
    commands.add_parser("keys", help="list connected phones")
    commands.add_parser("revoke", help="switch off a phone's key").add_argument("id", type=int)
    args = parser.parse_args(argv)
    store = Store(args.data)
    if args.command == "serve":
        import uvicorn
        uvicorn.run(create_app(store), host=args.host, port=args.port)
    elif args.command == "link":
        print("healthr://connect?" + urlencode({"url": args.url, "code": store.new_code()}))
    elif args.command == "keys":
        for key_id, name, created in store.keys():
            print(key_id, name, time.strftime("%Y-%m-%d", time.localtime(created)))
    elif not store.revoke(args.id):
        parser.error("no key has that number")


if __name__ == "__main__":
    main()
