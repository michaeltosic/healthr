"""The door agents use: the same tools over MCP and over plain HTTP, each behind the agent's own key.

An agent sees meals, blocks, food goals, its own words and cards and, with the health right only, the
Apple Health numbers the phone sent. It never sees another agent's words or a photo. What the phone learned
about foods is used to count a plate as the phone would, and is not listed.
"""
import asyncio
import contextlib
import copy
import datetime as dt
import functools
import hashlib
import hmac
import ipaddress
import json
import logging
import re
import threading
import time
import unicodedata
import urllib.parse
import urllib.request
import uuid
from pathlib import Path
from typing import Annotated, Literal

from fastapi import Header
from mcp import types
from mcp.server.lowlevel import Server
from mcp.server.streamable_http_manager import StreamableHTTPSessionManager
from mcp.server.transport_security import TransportSecuritySettings
from pydantic import BaseModel, BeforeValidator, ConfigDict, Field, ValidationError
from starlette.requests import Request
from starlette.responses import JSONResponse, PlainTextResponse
from starlette.routing import Route

import healthr_food
from healthr_food import MACROS as FOOD_GOALS, values

# Swift writes a date as seconds from 2001.
EPOCH_2001 = 978_307_200
FOOD_AREA = "00000000-0000-0000-0000-000000000001"
NUMBERS = {"protein": "Protein", "kcal": "Calories", "sleep": "Sleep", "asleep": "Asleep by", "steps": "Steps",
           "weight": "Weight", "meals": "Meals logged"}
# Parts of a composed block, as Part in the app reads them: those filled by a number, and those that stand alone.
NUMBER_PARTS = ("number", "gauge", "left", "line", "pareto")
PLAIN_PARTS = {"photos": "Meal photos", "goal": "Goal band"}
NOTE_LIMIT = 140
# The goal band. Removing it saves it with the face "off", so that the app can tell that from a Home saved before
# the band was a block.
GOAL_BLOCK = "00000000-0000-0000-0001-000000000007"
# Mirrors Snapshot.firstHome in the app: what Home shows until it is changed, which the store is not sent.
FIRST_HOME = {GOAL_BLOCK: {"id": GOAL_BLOCK, "face": "parts", "size": 2, "parts": ["goal"], "widget": False}} | {
    f"00000000-0000-0000-0001-{n:012d}": {"id": f"00000000-0000-0000-0001-{n:012d}", "number": number, "face": face,
                                          "size": size, "parts": [], "widget": False}
    for n, (number, face, size) in enumerate((
        ("protein", "today", 1), ("kcal", "today", 1), ("sleep", "trend", 2), ("protein", "pareto", 2),
        ("steps", "today", 1), ("asleep", "today", 1), ("weight", "trend", 2)))
}
RIGHT_NAMES = {"read": "Read", "comment": "Comment", "correct": "Correct", "add_blocks": "Add blocks",
               "health": "Apple Health numbers", "goals": "Propose goals", "advice": "Write advice",
               "insights": "Write insights"}
OPEN_CARDS = 10
# The longest sentence each place in the app is made for.
TEXT_LIMIT = 200
SKILLS = Path(__file__).resolve().parent.parent / "profile" / "skills"
UNKNOWN_KEY = ("This key is switched off or unknown. In healthr, open the profile, then Agents: ask the person to "
               "switch Connected on, or to add an agent. Send the key as the header Authorization: Bearer <key>.")
INSTRUCTIONS = (
    "healthr is one person's food diary. You act with your own key, everything you write carries your name, and "
    "the person can undo it. Read the resource healthr://guide (or GET /v1/agent/guide) once: it lists every "
    "tool with a worked example. Start with today: the goal, what was eaten, what is left and the next meal. "
    "read_days looks further back. To follow what happens, call read_events with the mark "
    "from your last call. Name foods and grams only: the person's iPhone counts the numbers from its food "
    "table, so never send calories. Where the person corrected a meal, ask with put_card and the change. A refusal says "
    "what to send instead."
)


class Refused(Exception):
    pass


class Args(BaseModel):
    model_config = ConfigDict(extra="forbid")


Id = Annotated[str, Field(pattern=r"^[A-Za-z0-9-]{1,64}$")]
Words = Annotated[str, Field(min_length=1, max_length=500)]


class Item(Args):
    name: str = Field(min_length=1, max_length=80)
    grams: int = Field(ge=1, le=5000)


Items = Annotated[list[Item], Field(min_length=1, max_length=50)]
Share = Annotated[float, Field(gt=0, le=10)]


class ReadDays(Args):
    start: dt.date | None = Field(default=None, alias="from")
    end: dt.date | None = Field(default=None, alias="to")


class ReadEvents(Args):
    since: int = Field(default=0, ge=0)


class Nothing(Args):
    pass


class AddEntry(Args):
    items: Items
    time: dt.datetime | None = None
    words: str = Field(default="", max_length=500)
    share: Share = 1


class Change(Args):
    items: Items | None = None
    time: dt.datetime | None = None
    words: Words | None = None
    share: Share | None = None


class CorrectEntry(Change):
    id: Id
    version: int = Field(ge=0)
    card: Id | None = None


class Comment(Args):
    entry: Id
    text: Words


class PutCard(Args):
    question: Words | None = None
    result: Words | None = None
    choices: list[Annotated[str, Field(min_length=1, max_length=30)]] | None = Field(default=None, min_length=1, max_length=3)
    entry: Id | None = None
    change: Change | None = None


class PlateCheck(Args):
    items: Items
    share: Share = 1


def plain(text):
    """One line with no control characters: the app shows it as it is, never as markup."""
    return "".join(c for c in " ".join(text.split()) if unicodedata.category(c) != "Cc") if isinstance(text, str) else text


Sentence = Annotated[str, BeforeValidator(plain), Field(min_length=1, max_length=TEXT_LIMIT)]


class ProposeGoal(Args):
    kcal: int = Field(ge=healthr_food.BOUNDS["kcal"][0], le=healthr_food.BOUNDS["kcal"][1])
    protein: int = Field(ge=healthr_food.BOUNDS["protein"][0], le=healthr_food.BOUNDS["protein"][1])
    carbs: int = Field(ge=healthr_food.BOUNDS["carbs"][0], le=healthr_food.BOUNDS["carbs"][1])
    fat: int = Field(ge=healthr_food.BOUNDS["fat"][0], le=healthr_food.BOUNDS["fat"][1])
    reason: Sentence | None = None


class WriteAdvice(Args):
    text: Sentence


class InsightBlock(Args):
    number: Literal["protein", "kcal", "sleep", "asleep", "steps", "weight", "meals"]
    face: Literal["today", "trend", "pareto"] = "today"


class WriteInsight(Args):
    text: Sentence
    block: InsightBlock | None = None


class ReadCard(Args):
    id: Id


class OfferBlock(Args):
    number: Literal["protein", "kcal", "sleep", "asleep", "steps", "weight", "meals"] | None = None
    face: Literal["today", "trend", "pareto"] | None = None
    parts: list[str] | None = None
    size: Literal[1, 2] = 1
    reason: Words | None = None


class ChangeBlock(Args):
    id: Id
    version: int = Field(ge=0)
    face: Literal["today", "trend", "pareto"] | None = None
    size: Literal[1, 2] | None = None


class RemoveBlock(Args):
    id: Id
    version: int = Field(ge=0)


class Undo(Args):
    change: int = Field(ge=1)


def part_title(part):
    """A part's name for the person, or a refusal that says why it cannot be drawn."""
    kind, colon, rest = part.partition(":")
    if kind == "note":
        words = rest.strip()
        if not words or len(words) > NOTE_LIMIT:
            raise Refused(f'A note needs 1 to {NOTE_LIMIT} characters after "note:".')
        return "A note"
    if kind in PLAIN_PARTS and not colon:
        return PLAIN_PARTS[kind]
    if kind not in NUMBER_PARTS or rest not in NUMBERS:
        raise Refused(f'"{part}" is no part. The parts are {", ".join(NUMBER_PARTS)}, each with a number such as '
                      f'"gauge:protein" ({", ".join(NUMBERS)}); photos; goal; and "note:" followed by your words.')
    if kind in ("gauge", "left") and rest in ("asleep", "weight"):
        raise Refused(f"{NUMBERS[rest]} has no goal to fill toward, so it takes no gauge and no left. "
                      f'Send "number:{rest}" or "line:{rest}".')
    return f"{NUMBERS[rest]} left" if kind == "left" else f"{NUMBERS[rest]} {kind}"


def parts_title(parts, size):
    if not 1 <= len(parts) <= 3:
        raise Refused("A block holds 1 to 3 parts.")
    titles = [part_title(part) for part in parts]
    if len(parts) > 1 and "goal" in parts:
        raise Refused("The goal band stands alone in its block.")
    if len(parts) == 3 and size != 2:
        raise Refused("Three parts need size 2.")
    return ", ".join(titles)


def block_title(data):
    if data.get("number"):
        return NUMBERS.get(data["number"], "one")
    if data.get("parts") == ["goal"]:
        return "Your goal"
    return ", ".join("A note" if part.startswith("note:") else part_title(part) for part in data.get("parts", []))


def uid():
    return str(uuid.uuid4()).upper()


def agent_id(key):
    return f"A9E00000-0000-4000-8000-{key.id:012X}"


def to_app_time(moment, zone):
    if moment.tzinfo is None:
        moment = moment.replace(tzinfo=zone)
    return moment.timestamp() - EPOCH_2001


def iso(seconds, zone):
    return dt.datetime.fromtimestamp(seconds + EPOCH_2001, zone).isoformat(timespec="minutes")


def plate_items(items, before, others):
    """The app's rows for named foods. A food the diary knows keeps its numbers; a new one waits for the phone."""
    known = {}
    for plate in [*others, before]:
        for row in (plate or {}).get("items", []):
            if row.get("food"):
                known[row["name"].lower()] = row["food"]
    rows = []
    for item in items:
        row = {"name": item.name, "grams": item.grams, "usual": False}
        if item.name.lower() in known:
            row["food"] = known[item.name.lower()]
        rows.append(row)
    return rows


def plate_of(entry):
    return entry["meal"][-1]["plate"] if entry.get("meal") else {"items": [], "share": 1}


def entry_view(record, zone):
    data, plate = record["data"], plate_of(record["data"])
    return {"id": data["id"], "version": record["version"], "time": iso(data["time"], zone), "kind": data["kind"],
            "words": data.get("words", ""), "share": plate["share"],
            "items": [{"name": i["name"], "grams": i["grams"], "counted": bool(i.get("food"))} for i in plate["items"]],
            "values": data.get("values", {}), "by": record.get("by"),
            "corrected_by_person": record.get("corrected", False)}


def asked(change):
    """A change as it is compared: what the card showed against what is sent."""
    return change.model_dump(mode="json", include=set(Change.model_fields), exclude_none=True)


def meal_name(entry):
    return ", ".join(i["name"] for i in plate_of(entry)["items"]) or entry.get("words") or "no food"


def differences(before, after, zone):
    """Each part of a meal that differs, in words for the person."""
    lines, left = [], list(plate_of(after)["items"])
    for item in plate_of(before)["items"]:
        match = next((i for i in left if i["name"] == item["name"]), None)
        if match is None:
            lines.append(f"took out {item['name']}")
            continue
        left.remove(match)
        if match["grams"] != item["grams"]:
            lines.append(f"{item['name']} {item['grams']} g to {match['grams']} g")
    lines += [f"added {i['name']} {i['grams']} g" for i in left]
    old, new = plate_of(before)["share"], plate_of(after)["share"]
    if old != new:
        lines.append(f"eaten {old:g}× to {new:g}×")
    if before["time"] != after["time"]:
        lines.append(f"time {shown(before['time'], zone)} to {shown(after['time'], zone)}")
    if before.get("words", "") != after.get("words", ""):
        lines.append(f"words “{before.get('words', '')}” to “{after.get('words', '')}”")
    return lines


def shown(seconds, zone):
    return dt.datetime.fromtimestamp(seconds + EPOCH_2001, zone).strftime("%-d %b %H:%M")


def view(key, record, zone):
    """What this agent may see of a record, or None."""
    kind, data = record["kind"], record["data"]
    if kind in ("entries", "blocks"):
        if data is None:
            return {}
        if kind == "entries":
            return entry_view(record, zone)
        return {"id": data["id"], "version": record["version"], "number": data.get("number"), "face": data["face"],
                "size": data["size"], "parts": data.get("parts", [])}
    if kind in ("events", "cards"):
        if data is None or data.get("makerID") != agent_id(key):
            return None
        if kind == "events":
            return {"id": data["id"], "entry": data["entryID"], "text": data.get("words")}
        return card_view(record)
    if kind == "goals":
        if data is None:
            return None
        shown = {k: v for k, v in data["values"].items() if "health" in key.rights or k in FOOD_GOALS}
        return {"id": data["id"], "from": iso(data["from"], zone)[:10], "values": shown} if shown else None
    if kind == "health" and "health" in key.rights:
        if data is None:
            return {}
        if "workouts" in data:
            data = {**data, "workouts": [{**w, "start": iso(w["start"], zone)} for w in data["workouts"] or []]}
        return data
    return None


def card_view(record):
    data = record["data"]
    view = {"id": data["id"], "question": data.get("question"), "result": data.get("result"),
            "choices": data.get("choices"), "answered": data.get("answer") is not None, "answer": data.get("answer")}
    return {**view, "goal": data["goal"]} if data.get("goal") else view


class Door:
    def __init__(self, store):
        self.store = store
        server = Server("healthr", version="1", instructions=INSTRUCTIONS, on_list_tools=self._list_tools,
                        on_call_tool=self._call_tool, on_list_resources=self._list_resources,
                        on_read_resource=self._read_resource)
        # Origin is refused below, and every request needs a key, so the address may be any name.
        self.mcp = StreamableHTTPSessionManager(
            app=server, stateless=True, json_response=True,
            security_settings=TransportSecuritySettings(enable_dns_rebinding_protection=False))

    def agent(self, headers):
        scheme, _, secret = headers.get("authorization", "").partition(" ")
        key = self.store.who(secret) if scheme == "Bearer" else None
        return key if key and not key.phone else None

    def call(self, headers, name, arguments):
        """(status, answer). The key is looked up on every call, so switching it off counts at once."""
        key = self.agent(headers)
        if not key:
            return 401, {"error": UNKNOWN_KEY}
        if name not in TOOLS:
            return 404, {"error": f"There is no tool {name}. Call one of: {', '.join(TOOLS)}."}
        tool = TOOLS[name]
        if tool["right"] and tool["right"] not in key.rights:
            return 403, {"error": f"This key may not call {name}. Ask the person to switch on "
                                  f"“{RIGHT_NAMES[tool['right']]}” for {key.name} in healthr (profile, Agents), "
                                  "then send this again."}
        try:
            args = tool["args"].model_validate(arguments or {})
            return 200, getattr(self, "_" + name)(key, args)
        except ValidationError as error:
            wrong = "; ".join(f"{'.'.join(map(str, e['loc'])) or 'arguments'}: {e['msg']}" for e in error.errors())
            return 422, {"error": f"{wrong}. Send {name} like this: {json.dumps(tool['example'])}"}
        except Refused as error:
            return 409, {"error": str(error)}

    # Reading

    def _visible(self, key, since=0):
        """Every record changed after `since` that this agent may see, oldest change first, and the mark."""
        zone, found = self.store.time_zone(), self.store.records(since)
        seen = []
        for what, records in (("changed", found["records"]), ("removed", found["removed"])):
            for record in records:
                data = view(key, record, zone)
                if data is not None:
                    seen.append({"mark": record["version"], "what": what, "kind": record["kind"], "id": record["id"],
                                 "by": record["by"], "data": data if what == "changed" else None})
        return sorted(seen, key=lambda e: e["mark"]), found["mark"]

    def _read_days(self, key, args):
        zone = self.store.time_zone()
        end = args.end or dt.datetime.now(zone).date()
        start = args.start or end - dt.timedelta(days=6)
        if not 0 <= (end - start).days < 62:
            raise Refused('Ask for 1 to 62 days, oldest first, such as {"from": "2026-05-01", "to": "2026-05-07"}.')
        # One reading, so the mark never passes a change these days do not show.
        found = self.store.records()
        days = {(start + dt.timedelta(days=n)).isoformat(): {"meals": []} for n in range((end - start).days + 1)}
        goals = []
        for record in found["records"]:
            data = record["data"]
            if record["kind"] == "entries":
                meal = entry_view(record, zone)
                if meal["time"][:10] in days:
                    days[meal["time"][:10]]["meals"].append(meal)
            elif record["kind"] == "goals" and "kcal" in data["values"]:
                goals.append(data)
            elif record["kind"] == "health" and record["id"] in days:
                numbers = view(key, record, zone)
                if numbers:
                    days[record["id"]]["health"] = numbers
        goals.sort(key=lambda g: g["from"])
        for date, day in days.items():
            day["date"] = date
            day["meals"].sort(key=lambda m: m["time"])
            day["totals"] = {k: sum(m["values"].get(k, 0) for m in day["meals"]) for k in FOOD_GOALS}
            past = [g for g in goals if iso(g["from"], zone)[:10] <= date]
            if past:
                day["goal"] = {k: past[-1]["values"][k] for k in FOOD_GOALS if k in past[-1]["values"]}
        return {"mark": found["mark"], "days": list(days.values())}

    def _diary(self):
        """What today and plate_check count from, read at one moment."""
        zone, found = self.store.time_zone(), self.store.records()
        meals, goals, memory = [], [], {}
        for record in found["records"]:
            data = record["data"]
            if record["kind"] == "entries" and data["kind"] == "meal":
                meals.append((dt.datetime.fromtimestamp(data["time"] + EPOCH_2001, zone), record))
            elif record["kind"] == "goals" and "kcal" in data["values"]:
                goals.append(data)
            elif record["kind"] == "memory" and record["id"] == "food":
                memory = data
        now = dt.datetime.now(zone)
        return now, sorted(meals, key=lambda m: m[0]), sorted(goals, key=lambda g: g["from"]), memory

    @staticmethod
    def _goal(goals, day, zone):
        past = [g for g in goals if iso(g["from"], zone)[:10] <= day.isoformat()]
        return {m: healthr_food.rounded(past[-1]["values"].get(m, 0)) for m in FOOD_GOALS} if past else None

    @staticmethod
    def _eaten(meals, day):
        return {m: sum(healthr_food.rounded(r["data"]["values"].get(m, 0)) for t, r in meals if t.date() == day)
                for m in FOOD_GOALS}

    def _next_meal(self, now, meals, goals):
        coming = healthr_food.next_meal([t for t, _ in meals], now)
        if not coming:
            return None
        day = coming["at"].date()
        goal = self._goal(goals, day, now.tzinfo)
        carries = goal and healthr_food.target(goal, self._eaten(meals, day), coming["open"])
        return {"meal": coming["meal"], "at": coming["at"].isoformat(timespec="minutes"), "carries": carries}

    def _today(self, key, args):
        now, meals, goals, _ = self._diary()
        goal, eaten = self._goal(goals, now.date(), now.tzinfo), self._eaten(meals, now.date())
        return {"date": now.date().isoformat(), "time": now.strftime("%H:%M"), "goal": goal, "eaten": eaten,
                "left": goal and {m: goal[m] - eaten[m] for m in FOOD_GOALS},
                "meals": [entry_view(r, now.tzinfo) for t, r in meals if t.date() == now.date()],
                "next_meal": self._next_meal(now, meals, goals)}

    def _plate_check(self, key, args):
        now, meals, goals, memory = self._diary()
        plates = [plate_of(r["data"]) for _, r in sorted(meals, key=lambda m: m[1]["version"])]
        # The diary's own foods keep their numbers, as for a meal an agent adds; the table counts the rest.
        rows = plate_items(args.items, None, plates)
        known = [row["food"] for plate in plates for row in plate["items"] if row.get("food")]
        for row in rows:
            if "food" not in row and (food := healthr_food.table().match(row["name"], memory, known)):
                row["food"] = food
        plate = {"items": rows, "share": args.share}
        answer = {"items": [{"name": r["name"], "grams": r["grams"], "counted_as": r.get("food", {}).get("name")}
                            for r in rows],
                  "totals": {m: int(v) for m, v in values(plate).items()},
                  "not_counted": [r["name"] for r in rows if "food" not in r], "food_data": healthr_food.CREDIT}
        goal = self._goal(goals, now.date(), now.tzinfo)
        if not goal:
            return {**answer, "note": "No goal yet, so there is nothing to compare with. Propose one with "
                                      "propose_goal."}
        advised = healthr_food.advice(plate, goal, self._eaten(meals, now.date()),
                                      healthr_food.meals_to_come([t for t, _ in meals], now), memory)
        if not advised:
            return {**answer, "note": "No food here is in the table. Name foods as a food table would."}
        aim = advised["target"]
        # Above zero the plate has too much, below it too little.
        return {**answer, "target": aim, "gaps": {m: answer["totals"][m] - aim[m] for m in FOOD_GOALS},
                "line": advised["line"], "fits": advised["fits"], "suggestions": advised["suggestions"]}

    def _read_events(self, key, args):
        events, mark = self._visible(key, args.since)
        more = len(events) > 200
        if more:
            events = events[:200]
            mark = events[-1]["mark"]
        return {"mark": mark, "more": more, "events": events}

    def _blocks(self, db):
        """Home's blocks by id as (data, version, corrected), with the first ones while Home was never changed."""
        blocks = {} if self.store.record("memory", "home", db) else {
            i: (copy.deepcopy(data), 0, False) for i, data in FIRST_HOME.items()}
        for rid, data, version, corrected, deleted in db.execute(
                "SELECT id, data, version, corrected, deleted FROM records WHERE kind='blocks' ORDER BY n"):
            if deleted is None:
                blocks[rid] = (json.loads(data), version, bool(corrected))
            else:
                blocks.pop(rid, None)
        for (rid,) in db.execute("SELECT id FROM gone WHERE kind='blocks'"):
            blocks.pop(rid, None)
        return blocks

    def _read_blocks(self, key, args):
        with self.store._open() as db:
            blocks = self._blocks(db)
        return {"blocks": [{"id": i, "version": v, "number": d.get("number"), "face": d["face"], "size": d["size"],
                            "parts": d.get("parts", []), "corrected_by_person": c}
                           for i, (d, v, c) in blocks.items() if d["face"] != "off"]}

    def _read_card(self, key, args):
        found = self.store.record("cards", args.id)
        if not found or found[0].get("makerID") != agent_id(key):
            raise Refused("You have no card with that id. Send the id put_card or offer_block gave you.")
        return card_view({"data": found[0]})

    # Writing

    def _write(self, db, key, kind, rid, data):
        change = self.store.agent_write(db, key, kind, rid, data)
        if change is None:
            raise Refused("That is what the store holds already, so send only what should change.")
        return {"id": rid, "version": change, "change": change}

    def _entry(self, db, rid):
        found = self.store.record("entries", rid, db)
        if not found:
            raise Refused(f"No entry has the id {rid}. Take an id from read_days or read_events.")
        return found

    def _other_plates(self, db):
        rows = db.execute("SELECT data FROM records WHERE kind='entries' AND deleted IS NULL ORDER BY version")
        return [plate_of(json.loads(data)) for data, in rows]

    def _add_entry(self, key, args):
        zone = self.store.time_zone()
        now = time.time() - EPOCH_2001
        with self.store._tx() as db:
            plate = {"items": plate_items(args.items, None, self._other_plates(db)), "share": args.share}
            entry = {"id": uid(), "areaID": FOOD_AREA, "time": now if args.time is None else to_app_time(args.time, zone),
                     "kind": "meal", "values": values(plate), "words": args.words, "photos": [],
                     "makerID": agent_id(key),
                     "meal": [{"plate": plate, "time": now, "makerID": agent_id(key), "by": key.name}]}
            done = self._write(db, key, "entries", entry["id"], entry)
        return {**done, **self._uncounted(plate)}

    def _uncounted(self, plate):
        new = [i["name"] for i in plate["items"] if not i.get("food")]
        return {"not_counted_yet": new, "note": "The person's iPhone counts these from its food table when it "
                                                "next opens. Do not send calories."} if new else {}

    def _changed(self, db, key, entry, change, zone):
        """The meal as `change` would leave it, and what to say about foods still to be counted."""
        entry, added = copy.deepcopy(entry), {}
        now = time.time() - EPOCH_2001
        if change.time is not None:
            entry["time"] = to_app_time(change.time, zone)
        if change.words is not None:
            entry["words"] = change.words
        if change.items is not None or change.share is not None:
            if not entry.get("meal"):
                raise Refused("This entry has no list of foods. Send only time or words.")
            before = plate_of(entry)
            plate = {"items": before["items"] if change.items is None
                     else plate_items(change.items, before, self._other_plates(db)),
                     "share": before["share"] if change.share is None else change.share}
            entry["meal"].append({"plate": plate, "time": now, "makerID": agent_id(key), "by": key.name})
            entry["values"] = values(plate)
            added = self._uncounted(plate)
        return entry, added

    def _correct_entry(self, key, args):
        zone = self.store.time_zone()
        if not asked(args):
            raise Refused("Send what should change: items, share, time or words. items replaces the whole list.")
        with self.store._tx() as db:
            entry, version, corrected = self._entry(db, args.id)
            if args.version != version:
                now = ""
                if "read" in key.rights:
                    held = {"data": entry, "version": version, "corrected": corrected}
                    now = f" It is now: {json.dumps(entry_view(held, zone))}"
                raise Refused(f"This entry is at version {version}, not {args.version}: it changed after you read "
                              f"it.{now} Send correct_entry again with version {version} if your change still holds.")
            if corrected and not self._allowed(db, key, args.card, args.id, {"version": version, **asked(args)}):
                raise Refused(
                    "The person corrected this entry, so it stays. To change it, ask them with the exact change: "
                    "put_card " + json.dumps({"entry": args.id, "question": "May I make this change?",
                                              "change": asked(args)})
                    + ". When read_card answers Yes, send correct_entry again with the same change and that card's "
                      "id as card. Or say what you noticed with comment.")
            entry, added = self._changed(db, key, entry, args, zone)
            return {**self._write(db, key, "entries", args.id, entry), **added}

    def _allowed(self, db, key, card_id, entry_id, change):
        """A Yes the person gave this agent to exactly this change of the meal as it still is, so it counts once."""
        found = card_id and self.store.record("cards", card_id, db)
        if not found:
            return False
        card = found[0]
        return (card.get("makerID") == agent_id(key) and card.get("entryID") == entry_id
                and card.get("answer") == "Yes" and "change" in card and json.loads(card["change"]) == change)

    def _comment(self, key, args):
        with self.store._tx() as db:
            self._entry(db, args.entry)
            event = {"id": uid(), "entryID": args.entry, "makerID": agent_id(key), "changeID": uid(),
                     "words": args.text, "time": time.time() - EPOCH_2001, "by": key.name}
            return self._write(db, key, "events", event["id"], event)

    def _slot(self, key, slot, **fields):
        """Each agent has one card in each place, so writing again replaces it and undo brings the earlier back."""
        rid = str(uuid.uuid5(uuid.NAMESPACE_OID, f"{agent_id(key)}/{slot}")).upper()
        card = {"id": rid, "slot": slot, "makerID": agent_id(key), "by": key.name, "time": time.time() - EPOCH_2001,
                **{k: v for k, v in fields.items() if v is not None}}
        with self.store._tx() as db:
            return self._write(db, key, "cards", rid, card)

    def _propose_goal(self, key, args):
        energy = 4 * args.protein + 4 * args.carbs + 9 * args.fat
        if abs(energy - args.kcal) > 50:
            raise Refused(f"Those macros come to {energy} kcal (4 × protein + 4 × carbs + 9 × fat), not {args.kcal}. "
                          "Change carbs or fat, or kcal, until the two are within 50.")
        now, _, goals, _ = self._diary()
        split = {m: getattr(args, m) for m in FOOD_GOALS}
        current = self._goal(goals, now.date(), now.tzinfo)
        if split == current:
            raise Refused("That is the goal already, so there is nothing to confirm.")
        def amounts(of):
            # A number and its unit stay on one line of the card.
            return (f"{of['kcal']:,}\u00a0kcal", f"{of['protein']}\u00a0g protein, {of['carbs']}\u00a0g carbs, "
                    f"{of['fat']}\u00a0g fat")

        energy, grams = amounts(split)
        detail = f"{energy} a day\n{grams}"
        if current:
            detail += "\nNow: " + ", ".join(amounts(current))
        if args.reason:
            detail += f"\n{args.reason}"
        done = self._slot(key, "goal", question="Set this goal?", choices=["Set goal", "Not now"], detail=detail,
                          goal={m: float(v) for m, v in split.items()})
        return {**done, "note": "It counts only after the person presses Set goal. read_card tells you their answer."}

    def _write_advice(self, key, args):
        now, meals, goals, _ = self._diary()
        coming = self._next_meal(now, meals, goals)
        if not coming:
            raise Refused("No meal is coming that advice could be for.")
        at = dt.datetime.fromisoformat(coming["at"])
        done = self._slot(key, "advice", result=args.text, mealTime=to_app_time(at, now.tzinfo))
        return {**done, "for": {"meal": coming["meal"], "at": coming["at"]}}

    def _write_insight(self, key, args):
        block = args.block and {"number": args.block.number, "face": args.block.face, "size": 2}
        return self._slot(key, "insight", result=args.text, block=block)

    def _card(self, db, key, **fields):
        open_cards = db.execute(
            "SELECT COUNT(*) FROM records WHERE kind='cards' AND deleted IS NULL AND json_extract(data, '$.makerID')=?"
            " AND json_extract(data, '$.answer') IS NULL AND json_extract(data, '$.slot') IS NULL",
            (agent_id(key),)).fetchone()[0]
        if open_cards >= OPEN_CARDS:
            raise Refused(f"{OPEN_CARDS} of your cards still wait, and the person sees one at a time. Ask read_card "
                          "for their answers, or undo a card you no longer need.")
        card = {"id": uid(), "makerID": agent_id(key), "by": key.name, "time": time.time() - EPOCH_2001,
                **{k: v for k, v in fields.items() if v is not None}}
        return self._write(db, key, "cards", card["id"], card)

    def _put_card(self, key, args):
        if (args.question is None) == (args.result is None):
            raise Refused('Send one question or one result, such as {"question": "Did you train today?", '
                          '"choices": ["Yes", "No"]}.')
        if args.choices and not args.question:
            raise Refused("choices answer a question. Send a result without them; the person presses Got it.")
        if args.change and (not args.entry or not args.question or args.choices or not asked(args.change)):
            raise Refused('A change goes with a question and the meal it is about, and without choices: the person '
                          'answers Yes or No, such as {"entry": "…", "question": "May I make this change?", '
                          '"change": {"share": 0.5}}.')
        zone = self.store.time_zone()
        with self.store._tx() as db:
            choices, detail, change = args.choices, None, None
            if args.entry:
                entry, version, _ = self._entry(db, args.entry)
                # The app shows this under the question, so the person sees which meal and what exactly.
                detail = f"{meal_name(entry)}, {shown(entry['time'], zone)}"
                if args.change:
                    lines = differences(entry, self._changed(db, key, entry, args.change, zone)[0], zone)
                    if not lines:
                        raise Refused("That is what the meal holds already, so there is nothing to ask.")
                    detail += ":\n" + "\n".join(lines)
                    choices = ["Yes", "No"]
                    change = json.dumps({"version": version, **asked(args.change)}, sort_keys=True)
            return self._card(db, key, question=args.question, result=args.result, choices=choices,
                              entryID=args.entry, detail=detail, change=change)

    def _offer_block(self, key, args):
        if (args.number is None) == (args.parts is None):
            raise Refused('Send a number or parts, one of the two, such as {"number": "protein"} or '
                          '{"parts": ["gauge:protein"]}.')
        if args.number:
            block = {"number": args.number, "face": args.face or "today", "size": args.size, "parts": []}
            question = f"Add a {NUMBERS[args.number]} block to Home?"
        else:
            if args.face:
                raise Refused("face belongs to a number block. Send parts without it.")
            block = {"face": "parts", "size": args.size, "parts": args.parts}
            question = f"Add this block to Home? {parts_title(args.parts, args.size)}"
        with self.store._tx() as db:
            return self._card(db, key, question=args.reason or question, choices=["Add", "Not now"], block=block)

    def _own_block(self, db, args):
        """The block an agent may write, checked inside the write, so that nothing lands in between."""
        blocks = self._blocks(db)
        if args.id not in blocks or blocks[args.id][0]["face"] == "off":
            raise Refused(f"Home has no block with the id {args.id}. Take an id from read_blocks.")
        data, version, corrected = blocks[args.id]
        if version != args.version:
            raise Refused(f"This block is at version {version}. Read it with read_blocks and send version {version}.")
        if corrected:
            raise Refused("The person changed this block, so it stays as they left it. Offer another with "
                          "offer_block.")
        if not self.store.record("blocks", args.id, db):
            # A first block is not in the store yet, and only what is there can be put back.
            self.store.seed(db, "blocks", args.id, data)
        return data

    def _change_block(self, key, args):
        if args.face is None and args.size is None:
            raise Refused('Send face or size, such as {"id": "…", "version": 0, "face": "trend"}. A block keeps its '
                          "number: for another number, offer a new block with offer_block.")
        with self.store._tx() as db:
            data = self._own_block(db, args)
            if not data.get("number"):
                if args.face:
                    raise Refused("A block of parts has no face. Send size only, or offer another with offer_block.")
                parts_title(data.get("parts", []), args.size)
            data.update({k: v for k, v in (("face", args.face), ("size", args.size)) if v is not None})
            return self._write(db, key, "blocks", args.id, data)

    def _remove_block(self, key, args):
        with self.store._tx() as db:
            data = self._own_block(db, args)
            if args.id == GOAL_BLOCK:
                return self._write(db, key, "blocks", args.id, {**data, "face": "off"})
            return self._write(db, key, "blocks", args.id, None)

    def _undo(self, key, args):
        change = self.store.undo(key, args.change)
        if not change:
            raise Refused("Only your own change from the last 30 days can be undone, and only while nothing newer "
                          "touched the same record. Read it with read_events and correct it instead.")
        return {"change": change}

    # The person's side

    def overview(self):
        """For the app's profile card: each agent with its rights, and what agents did in the last 30 days."""
        agents = [{"id": key.id, "name": key.name, "on": key.on, "rights": sorted(key.rights), "wakes": bool(key.wake)}
                  for key, _ in self.store.agents()]
        with self.store._open() as db:
            rows = db.execute(
                f"SELECT c.n, c.maker, r.kind, c.before, c.after, c.at, {self.store.newest}, c.undone FROM changes c"
                " JOIN records r ON r.n=c.record WHERE c.agent IS NOT NULL AND c.at>? ORDER BY c.n DESC LIMIT 50",
                (self.store.clock() - 30 * 24 * 60 * 60,)).fetchall()
        zone = self.store.time_zone()
        did = [{"change": n, "agent": maker.rsplit(" #", 1)[0],
                "what": describe(kind, before and json.loads(before), after and json.loads(after), zone),
                "at": at, "undoable": bool(newest) and not undone, "undone": bool(undone)}
               for n, maker, kind, before, after, at, newest, undone in rows]
        return {"agents": agents, "did": did}

    def wake(self, kinds):
        """Tells each agent with a wake address that something is new, and nothing about it."""
        for key, secret in self.store.agents():
            hidden = {"memory", "areas"} | (set() if "health" in key.rights else {"health"})
            if key.on and key.wake and "read" in key.rights and kinds - hidden:
                threading.Thread(target=send_wake, args=(key.wake, secret), daemon=True).start()

    # MCP

    async def _list_tools(self, context, params):
        return types.ListToolsResult(tools=[
            types.Tool(name=name, description=tool["about"], input_schema=tool["args"].model_json_schema())
            for name, tool in TOOLS.items()])

    async def _call_tool(self, context, params):
        status, answer = await asyncio.to_thread(self.call, context.request.headers, params.name, params.arguments)
        text = answer["error"] if status != 200 else json.dumps(answer)
        return types.CallToolResult(content=[types.TextContent(type="text", text=text)], is_error=status != 200)

    async def _list_resources(self, context, params):
        return types.ListResourcesResult(resources=[types.Resource(
            uri="healthr://guide", name="guide", title="How to use healthr", mime_type="text/markdown",
            description="Every tool with a worked example.")] + [types.Resource(
            uri=f"healthr://skills/{name}", name=name, title=name.replace("-", " ").capitalize(),
            mime_type="text/markdown", description=skill["description"]) for name, skill in skills().items()])

    async def _read_resource(self, context, params):
        uri = str(params.uri)
        texts = {"healthr://guide": GUIDE,
                 **{f"healthr://skills/{name}": skill["text"] for name, skill in skills().items()}}
        if uri not in texts:
            raise MCPError(types.INVALID_PARAMS, f"There is no resource {uri}. Read one of: {', '.join(texts)}.")
        return types.ReadResourceResult(contents=[
            types.TextResourceContents(uri=uri, mime_type="text/markdown", text=texts[uri])])

    def add_routes(self, app):
        door = self

        class Mcp:
            async def __call__(self, scope, receive, send):
                request = Request(scope)
                if "origin" in request.headers:
                    answer = JSONResponse({"error": "Browsers have no way in. Call without an Origin header."}, 403)
                elif not door.agent(request.headers):
                    answer = JSONResponse({"error": UNKNOWN_KEY}, 401)
                else:
                    return await door.mcp.handle_request(scope, receive, send)
                await answer(scope, receive, send)

        app.router.routes.append(Route("/mcp", Mcp()))

        @app.get("/")
        def signpost():
            return PlainTextResponse(
                "healthr home store. Agents: MCP (streamable HTTP) at /mcp, or plain HTTP, guide first: "
                "GET /v1/agent/guide. Both take the header Authorization: Bearer <your key>.\n")

        @app.get("/v1/agent/guide")
        def guide(authorization: Annotated[str, Header()] = ""):
            if not door.agent({"authorization": authorization}):
                return JSONResponse({"error": UNKNOWN_KEY}, 401)
            return PlainTextResponse(GUIDE, media_type="text/markdown")

        @app.get("/v1/agent/skills/{name}")
        def skill(name: str, authorization: Annotated[str, Header()] = ""):
            if not door.agent({"authorization": authorization}):
                return JSONResponse({"error": UNKNOWN_KEY}, 401)
            found = skills().get(name)
            if not found:
                return JSONResponse({"error": f"There is no skill {name}. Read one of: {', '.join(skills())}."}, 404)
            return PlainTextResponse(found["text"], media_type="text/markdown")

        @app.post("/v1/agent/{name}")
        async def tool(name: str, request: Request):
            body = await request.body()
            try:
                arguments = json.loads(body) if body else {}
            except ValueError:
                return JSONResponse({"error": "Send a JSON object of the tool's arguments, or no body."}, 422)
            status, answer = await asyncio.to_thread(door.call, request.headers, name, arguments)
            return JSONResponse(answer, status)


@functools.cache
def skills():
    """The ready profile's skills by name, which the interface serves as they are."""
    found = {}
    for file in sorted(SKILLS.glob("*/SKILL.md")):
        text = file.read_text(encoding="utf-8")
        found[file.parent.name] = {"text": text, "description": re.search(r"^description: (.+)$", text, re.M)[1]}
    return found


def describe(kind, before, after, zone):
    """One line of what a change did, for the person."""
    data = after or before
    if kind == "entries":
        if before is None:
            return f"Added a meal: {meal_name(data)}"
        if after is None:
            return f"Removed a meal: {meal_name(data)}"
        return f"Corrected a meal: {', '.join(differences(before, after, zone)) or meal_name(data)}"
    if kind == "events":
        return f"{'Took back a comment' if after is None else 'Commented'}: {data.get('words')}"
    if kind == "cards" and data.get("slot"):
        what = {"goal": "Proposed a goal", "advice": "Wrote advice", "insight": "Wrote an insight"}[data["slot"]]
        text = data.get("result") or ", ".join(data.get("detail", "").split("\n")[:2]).replace("\u00a0", " ")
        if after is None:
            return f"Took back: {what}: {text}"
        return f"{what}: {text}" + (f" (answered {data['answer']})" if data.get("answer") else "")
    if kind == "cards":
        what = "Offered a block" if data.get("block") else "Asked" if data.get("question") else "Told you"
        return f"{'Took back: ' if after is None else ''}{what}: {data.get('question') or data.get('result')}"
    if kind == "blocks":
        removed = after is None or after.get("face") == "off"
        restored = before is None or before.get("face") == "off"
        return f"{'Removed' if removed else 'Restored' if restored else 'Changed'} a block: {block_title(data)}"
    return "Changed the diary"


def may_wake(address):
    """https anywhere, or plain http to this computer."""
    parts = urllib.parse.urlsplit(address)
    if not parts.hostname:
        return False
    if parts.scheme == "https":
        return True
    local = parts.hostname == "localhost"
    with contextlib.suppress(ValueError):
        local = ipaddress.ip_address(parts.hostname).is_loopback
    return parts.scheme == "http" and local


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def send_wake(address, secret):
    """A signed request with no content, as Agent OS signs what it sends: HMAC of '<timestamp>.<body>'."""
    body, stamp = b"{}", str(int(time.time()))
    signature = hmac.new(secret.encode(), stamp.encode() + b"." + body, hashlib.sha256).hexdigest()
    request = urllib.request.Request(address, data=body, method="POST", headers={
        "Content-Type": "application/json", "X-Healthr-Timestamp": stamp, "X-Healthr-Signature": "v1=" + signature})
    # No proxy: a wake to this computer must not leave it.
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect)
    try:
        opener.open(request, timeout=5).close()
    except (OSError, ValueError):
        # The agent reads by mark, so a missed wake loses nothing. The address is left out of the log.
        logging.warning("A wake request was not accepted.")


def _tool(right, args, about, example, result):
    return {"right": right, "args": args, "about": about, "example": example, "result": result}


ENTRY = "6F1C2A90-0000-4000-8000-000000000001"
BLOCK = "00000000-0000-0000-0001-000000000004"
CARD = "6F1C2A90-0000-4000-8000-000000000002"
# Made up, unlike BLOCK: an example sent as written must not change a block the person has.
OWN_BLOCK = "6F1C2A90-0000-4000-8000-000000000003"
WRITTEN = {"id": ENTRY, "version": 42, "change": 42}
MEAL = [{"name": "rice", "grams": 180}, {"name": "chicken breast", "grams": 150}]
GOAL = {"kcal": 1900, "protein": 140, "carbs": 210, "fat": 55, "reason": "More protein, as you asked."}
TOOLS = {
    "today": _tool(
        "read", Nothing, "One call for the day: the goal, what was eaten with its rows, what is left, and the next "
        "meal with its usual time and what it should carry. goal and left are null until there is a goal.", {},
        {"date": "2026-05-04", "time": "15:00", "goal": {"kcal": 1900, "protein": 110, "carbs": 240, "fat": 55},
         "eaten": {"kcal": 630, "protein": 40, "carbs": 70, "fat": 12},
         "left": {"kcal": 1270, "protein": 70, "carbs": 170, "fat": 43},
         "meals": [{"id": ENTRY, "version": 40, "time": "2026-05-04T12:30+02:00", "items": [{"name": "rice",
                    "grams": 180, "counted": True}], "values": {"kcal": 630}}],
         "next_meal": {"meal": "snack", "at": "2026-05-04T16:00+02:00",
                       "carries": {"kcal": 635, "protein": 35, "carbs": 85, "fat": 22}}}),
    "plate_check": _tool(
        "read", PlateCheck, "Count a plate before it is eaten, from the food table: totals, how far they are from "
        "what this meal should carry (gaps; below zero is too little), and the changes the app would offer. "
        "Nothing is written.", {"items": [{"name": "chili con carne", "grams": 300}]},
        {"items": [{"name": "chili con carne", "grams": 300, "counted_as": "Chili con carne"}],
         "totals": {"kcal": 540, "protein": 34, "carbs": 30, "fat": 30}, "not_counted": [],
         "target": {"kcal": 635, "protein": 35, "carbs": 85, "fat": 22},
         "gaps": {"kcal": -95, "protein": -1, "carbs": -55, "fat": 8}, "fits": False,
         "line": "Before you eat: 30 g of fat here. About 22 g keeps you on your goal.",
         "suggestions": [{"title": "Take half the chili con carne", "changes": "15 g less fat, 270 kcal less",
                          "items": [{"name": "chili con carne", "grams": 150}]}]}),
    "propose_goal": _tool(
        "goals", ProposeGoal, "Propose a goal for a day: kcal and grams of protein, carbs and fat, where 4 × protein "
        "+ 4 × carbs + 9 × fat is within 50 of kcal. The person sees it on a card and it counts only once they press "
        "Set goal. Your next proposal replaces this one. reason is one short sentence for the card.",
        GOAL, {**WRITTEN, "id": CARD, "note": "It counts only after the person presses Set goal."}),
    "write_advice": _tool(
        "advice", WriteAdvice, f"Advice for the next meal, in at most {TEXT_LIMIT} characters of plain text. It shows "
        "on Home, on the card of a meal about to be logged and in the next reminder, until a meal is logged. Your "
        "next advice replaces this one.", {"text": "Lentils or skyr tonight would close your protein gap."},
        {**WRITTEN, "id": CARD, "for": {"meal": "dinner", "at": "2026-05-04T19:00+02:00"}}),
    "write_insight": _tool(
        "insights", WriteInsight, f"One sentence about what you noticed, at most {TEXT_LIMIT} characters of plain "
        "text, on the person's goal card. block shows one number beside it: number is one of " + ", ".join(NUMBERS)
        + "; face is today, trend or pareto. Your next insight replaces this one.",
        {"text": "You reach your protein on the days you have it at breakfast.",
         "block": {"number": "protein", "face": "trend"}}, {**WRITTEN, "id": CARD}),
    "read_days": _tool(
        "read", ReadDays, "Meals, totals and goal of each day, the last 7 unless from and to say otherwise. With the "
        "health right also the Apple Health numbers the person sends.", {"from": "2026-05-04", "to": "2026-05-05"},
        {"mark": 41, "days": [{"date": "2026-05-04", "meals": [{"id": ENTRY, "version": 40, "time":
         "2026-05-04T12:30+02:00", "items": [{"name": "rice", "grams": 180, "counted": True}], "values": {"kcal": 630}}],
         "totals": {"kcal": 630}, "goal": {"kcal": 1900}}]}),
    "read_events": _tool(
        "read", ReadEvents, "What changed since a mark: entries, blocks, goals, answers to your cards. Keep the "
        "returned mark for the next call. more says to call again.", {"since": 41},
        {"mark": 42, "more": False, "events": [{"mark": 42, "what": "changed", "kind": "entries", "id": ENTRY,
         "by": "phone", "data": {"id": ENTRY, "version": 42}}]}),
    "read_blocks": _tool(
        "read", Nothing, "The blocks on Home, with the version to send when changing one.", {},
        {"blocks": [{"id": BLOCK, "version": 0, "number": "protein", "face": "pareto", "size": 2, "parts": []}]}),
    "add_entry": _tool(
        "correct", AddEntry, "Log a meal the person ate. Foods and grams only; time is when it was eaten (ISO 8601), "
        "now if left out; share is how much of it was eaten, 1 for all.",
        {"items": MEAL, "time": "2026-05-04T12:30+02:00", "words": "rice and chicken"}, WRITTEN),
    "correct_entry": _tool(
        "correct", CorrectEntry, "Change a meal. Send the version you read. items replaces the whole list. Where the "
        "person corrected the meal themselves, card is needed: your card with this exact change, answered Yes.",
        {"id": ENTRY, "version": 42, "items": [{"name": "rice", "grams": 200}]}, {**WRITTEN, "version": 43, "change": 43}),
    "comment": _tool("comment", Comment, "Say something about one meal. It shows on the meal with your name.",
                     {"entry": ENTRY, "text": "That is a good amount of protein."}, WRITTEN),
    "put_card": _tool(
        "comment", PutCard, "Put one question (with up to 3 choices, or answered in words) or one result on the "
        "person's Home. One card shows at a time, the rest wait. entry says which meal it is about. change asks "
        "to correct that meal (items, share, time or words): the card shows it with Yes and No.",
        {"question": "Did you train today?", "choices": ["Yes", "No"]}, {**WRITTEN, "id": CARD}),
    "read_card": _tool("comment", ReadCard, "Whether the person answered your card, and what they said.", {"id": CARD},
                       {"id": CARD, "answered": True, "answer": "Yes"}),
    "offer_block": _tool(
        "add_blocks", OfferBlock, "Offer a block for Home as a card with Add and Not now; the person can also make "
        "it a widget. Send number (" + ", ".join(NUMBERS) + ") with face today, trend or pareto, or instead parts: "
        "1 to 3 of " + ", ".join(NUMBER_PARTS) + ", each followed by a number as in gauge:protein (no gauge or left "
        f"of asleep or weight), or photos, goal (alone), or note: with up to {NOTE_LIMIT} characters. size is 1 or 2; "
        "three parts need 2.",
        {"number": "protein", "face": "trend", "size": 2}, {**WRITTEN, "id": CARD}),
    "change_block": _tool("add_blocks", ChangeBlock, "Change the face or size of a block on Home. A block of parts "
                          "has no face.",
                          {"id": OWN_BLOCK, "version": 7, "face": "trend"}, {**WRITTEN, "id": BLOCK}),
    "remove_block": _tool("add_blocks", RemoveBlock, "Take a block off Home. undo brings it back.",
                          {"id": OWN_BLOCK, "version": 7}, {**WRITTEN, "id": OWN_BLOCK}),
    "undo": _tool(None, Undo, "Undo your own change from the last 30 days, by the change number a write returned.",
                  {"change": 42}, {"change": 43}),
}

GUIDE = "\n".join([
    "# healthr for agents", "", INSTRUCTIONS, "",
    "## Calling", "",
    "- MCP: streamable HTTP at /mcp, header Authorization: Bearer <key>. Tool names are those below.",
    "- Plain HTTP: POST /v1/agent/<tool> with the arguments as a JSON object and the same header. "
    "The answer is JSON; a refusal is {\"error\": what to send instead}.", "",
    "## Rights", "",
    "The person switches each on or off: read, comment, correct, add blocks, Apple Health numbers, propose goals, "
    "write advice and write insights. Apple Health numbers, goals, advice and insights start off; a refusal names "
    "the switch to ask for. There are no photos here: they stay on the person's iPhone.", "",
    "## Skills", "",
    "How to do three things well. They are here in full, so there is nothing more to fetch; each is also the "
    "resource healthr://skills/<name> and GET /v1/agent/skills/<name>.", "",
    # Without its front matter, and one level under this section.
    *[re.sub(r"^# ", "### ", skill["text"].split("---\n", 2)[2].strip()) + "\n" for skill in skills().values()],
    "## Good to know", "",
    "- A meal's numbers come from the iPhone's food table. Name a food as plainly as a food table would "
    "(\"rice\", \"chicken breast\"); a new one counts once the iPhone has opened.",
    "- Every write returns a change number for undo, and a record's version. Send the version you read; "
    "if it changed meanwhile you are told the new one.",
    "- What the person corrected stays. Ask with put_card and the exact change before you make it:",
    "", "    POST /v1/agent/put_card",
    "    " + json.dumps({"entry": ENTRY, "question": "May I make this change?", "change": {"share": 0.5}}),
    "", "  When read_card answers Yes, send the same change with that card's id as card:", "",
    "    POST /v1/agent/correct_entry",
    "    " + json.dumps({"id": ENTRY, "version": 42, "share": 0.5, "card": CARD}), "",
    "- Calendars and other services are yours to read; write here only what you conclude from them.",
    "- Wake: if the person gave you a wake address, a POST with the body {} arrives when something is new. "
    "Check X-Healthr-Signature: \"v1=\" + hex HMAC-SHA256 of \"<X-Healthr-Timestamp>.{}\" with your wake "
    "secret, and refuse a timestamp older than five minutes. Then call read_events with your last mark.", "",
    "## Tools", "",
] + [line for name, tool in TOOLS.items() for line in (
    f"### {name}" + (f" (right: {RIGHT_NAMES[tool['right']]})" if tool["right"] else ""), "", tool["about"], "",
    f"    POST /v1/agent/{name}", f"    {json.dumps(tool['example'])}", "    answers",
    f"    {json.dumps(tool['result'])}", "")])
