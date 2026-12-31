"""Any agent may read, react, ask and add blocks under these rules: named keys with rights that switch off at
once, no health number without the health right, a guide an agent can work from, a signed wake with no content,
changes that name their maker and can be undone, and the person's correction winning. A phone's write beats what
agents wrote since and loses to what another phone wrote since, and a removed record stays removed unless the
phone that brings it back saw the removal. Meals and numbers are invented."""
import hashlib
import hmac
import http.server
import json
import sqlite3
import tempfile
import threading
import unittest
import urllib.parse
from pathlib import Path

from fastapi.testclient import TestClient

from healthr_agents import TOOLS, send_wake
from healthr_store import KEEP, Store, create_app

MEAL = "0F000000-0000-4000-8000-00000000000A"
PHONE = "00000000-0000-0000-0000-000000000002"
# 2026-05-04 12:30 UTC, as Swift writes it.
NOON = 799_590_600.0


def meal(rid=MEAL, grams=150, words="chicken and rice", when=NOON):
    plate = {"share": 1, "items": [
        {"name": "rice", "grams": grams, "usual": False,
         "food": {"id": "C352000", "name": "Rice, boiled", "per100g": {"kcal": 130.0, "protein": 2.5}}}]}
    return {"id": rid, "areaID": "00000000-0000-0000-0000-000000000001", "time": when, "kind": "meal",
            "values": {"kcal": 1.3 * grams}, "words": words, "photos": [], "makerID": PHONE,
            "meal": [{"plate": plate, "time": when, "makerID": PHONE}]}


class Agents(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder, self.now = folder.name, 1_800_000_000.0
        self.store = Store(self.folder, clock=lambda: self.now)
        app = create_app(self.store)
        self.client = TestClient(app)
        self.client.__enter__()
        self.addCleanup(self.client.__exit__, None, None, None)
        self.phone = self.connect()

    def connect(self):
        answer = self.client.post("/v1/pair", json={"code": self.store.new_code(), "name": "phone"})
        return {"Authorization": "Bearer " + answer.json()["key"]}

    def agent(self, name="Robin", rights=None, wake=None):
        answer = self.client.post("/v1/agents", json={"name": name, "wake": wake}, headers=self.phone).json()
        headers = {"Authorization": "Bearer " + answer["key"]}
        if rights is not None:
            for right in ("read", "comment", "correct", "add_blocks", "health", "goals", "advice", "insights"):
                self.switch(name, right, right in rights)
        return headers

    def switch(self, name, right, on):
        answer = self.client.post(f"/v1/agents/{self.number(name)}", json={"right": right, "on": on},
                                  headers=self.phone)
        self.assertEqual(answer.status_code, 200, answer.text)

    def number(self, name):
        listed = self.client.get("/v1/agents", headers=self.phone).json()["agents"]
        return next(a["id"] for a in listed if a["name"] == name)

    def call(self, agent, tool, **args):
        return self.client.post(f"/v1/agent/{tool}", json=args, headers=agent)

    def ok(self, agent, tool, **args):
        answer = self.call(agent, tool, **args)
        self.assertEqual(answer.status_code, 200, answer.text)
        return answer.json()

    def send(self, kind, rid, data, base=None, key=None, **more):
        record = {"kind": kind, "id": rid, "data": data, "base": base, **more}
        answer = self.client.post("/v1/records", json={"records": [record]}, headers=key or self.phone)
        self.assertEqual(answer.status_code, 200, answer.text)
        return answer.json()

    def held(self, kind="entries", rid=MEAL):
        found = self.client.get("/v1/records", headers=self.phone).json()["records"]
        return next((r["data"] for r in found if r["kind"] == kind and r["id"] == rid), None)

    def grams(self):
        return self.held()["meal"][-1]["plate"]["items"][0]["grams"]

    def log(self, **more):
        return self.send("entries", MEAL, meal(**more))["versions"][f"entries/{MEAL}"]

    def mcp(self, agent, method, params=None):
        body = {"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}}
        return self.client.post("/mcp", json=body,
                                headers={**agent, "Accept": "application/json, text/event-stream"})

    # Keys and rights

    def test_a_new_agent_has_every_right_but_health(self):
        self.agent()
        [listed] = self.client.get("/v1/agents", headers=self.phone).json()["agents"]
        self.assertEqual(listed["rights"], ["add_blocks", "comment", "correct", "read"])

    def test_the_database_holds_no_agent_key(self):
        key = self.agent()["Authorization"].split()[1]
        stored = b"".join(f.read_bytes() for f in self.store.file.parent.iterdir())
        self.assertNotIn(key.encode(), stored)

    def test_a_switched_off_key_is_refused_on_every_action(self):
        self.log()
        robin = self.agent()
        self.switch("Robin", "connected", False)
        answers = [self.call(robin, name, **tool["example"]) for name, tool in TOOLS.items()]
        answers += [self.client.get("/v1/agent/guide", headers=robin), self.mcp(robin, "tools/list"),
                    self.mcp(robin, "tools/call", {"name": "read_days", "arguments": {}}),
                    self.mcp(robin, "resources/read", {"uri": "healthr://guide"}),
                    self.client.get("/v1/records", headers=robin),
                    self.client.get("/v1/agents", headers=robin)]
        for answer in answers:
            self.assertEqual(answer.status_code, 401, answer.text)
        # The same key is let in again.
        self.switch("Robin", "connected", True)
        self.ok(robin, "read_days")

    def test_one_switch_leaves_the_others_as_they_are(self):
        self.agent()
        self.switch("Robin", "read", False)
        self.switch("Robin", "comment", False)
        [listed] = self.client.get("/v1/agents", headers=self.phone).json()["agents"]
        self.assertEqual(listed["rights"], ["add_blocks", "correct"])

    def test_an_agent_key_opens_nothing_of_the_phone(self):
        robin = self.agent()
        for answer in (self.client.get("/v1/records", headers=robin),
                       self.client.post("/v1/records", json={"records": []}, headers=robin),
                       self.client.get("/v1/agents", headers=robin),
                       self.client.post("/v1/agents", json={"name": "more"}, headers=robin),
                       self.client.post(f"/v1/agents/{self.number('Robin')}", json={"right": "health", "on": True},
                                        headers=robin)):
            self.assertEqual(answer.status_code, 403)
        self.assertEqual(self.call(self.phone, "read_days").status_code, 401)

    def test_without_a_right_the_refusal_names_the_switch(self):
        robin = self.agent(rights=["read"])
        answer = self.call(robin, "comment", entry=MEAL, text="Nice.")
        self.assertEqual(answer.status_code, 403)
        self.assertIn("Comment", answer.json()["error"])

    def test_a_refusal_says_what_to_send_instead(self):
        robin = self.agent()
        wrong = self.call(robin, "add_entry", items=[{"name": "rice", "kcal": 200}])
        self.assertEqual(wrong.status_code, 422)
        self.assertIn('"grams": 180', wrong.json()["error"])
        unknown = self.call(robin, "delete_everything")
        self.assertIn("read_days", unknown.json()["error"])

    def test_every_worked_example_of_the_guide_is_accepted(self):
        for name, tool in TOOLS.items():
            with self.subTest(name):
                tool["args"].model_validate(tool["example"])

    # Health numbers

    def test_without_the_health_right_no_action_gives_a_health_number(self):
        version = self.log()
        secrets = ("7777", "66.6", "4444", "88.5")
        self.send("health", "2026-05-04", {"day": "2026-05-04", "complete": True, "values": {"steps": 7777, "weight": 66.6},
                                           "workouts": [{"start": NOON, "type": "run", "minutes": 4444}]})
        self.send("goals", "0F000000-0000-4000-8000-00000000000B",
                  {"id": "0F000000-0000-4000-8000-00000000000B", "areaID": PHONE, "values": {"weight": 88.5},
                   "makerID": PHONE, "from": NOON})
        with_it = self.agent("Sam", rights=["read", "comment", "correct", "add_blocks", "health"])
        self.ok(with_it, "comment", entry=MEAL, text="7777 steps before this meal")
        self.ok(with_it, "put_card", result="You walked 7777 steps.")
        without = self.agent()
        calls = [("read_days", {"from": "2026-05-04", "to": "2026-05-04"}), ("read_events", {}), ("read_blocks", {}),
                 ("correct_entry", {"id": MEAL, "version": 0, "words": "x"}),
                 ("correct_entry", {"id": MEAL, "version": version, "words": "rice bowl"}),
                 *[(name, tool["example"]) for name, tool in TOOLS.items()]]
        said = self.client.get("/v1/agent/guide", headers=without).text
        said += "".join(self.call(without, name, **args).text for name, args in calls)
        for secret in secrets:
            self.assertNotIn(secret, said)
        seen = self.ok(with_it, "read_events")
        for secret in secrets:
            self.assertIn(secret, json.dumps(seen))

    # Which write wins

    def test_a_phones_write_beats_what_an_agent_wrote_since(self):
        seen = self.log()
        # Not the phone that wrote last, which may always write again.
        other = self.connect()
        robin = self.agent()
        self.ok(robin, "correct_entry", id=MEAL, version=seen, items=[{"name": "rice", "grams": 90}])
        answer = self.send("entries", MEAL, meal(grams=200), base=seen, key=other)
        self.assertEqual((answer["kept"], self.grams()), ([], 200))

    def test_a_phones_write_loses_to_what_another_phone_wrote_since(self):
        first = self.log()
        other = self.connect()
        newer = self.send("entries", MEAL, meal(grams=220), base=first, key=other)["versions"][f"entries/{MEAL}"]
        third = self.connect()
        for base in (first, None):
            answer = self.send("entries", MEAL, meal(grams=150, words="old copy"), base=base, key=third)
            [kept] = answer["kept"]
            self.assertEqual((kept["version"], kept["data"]["meal"][-1]["plate"]["items"][0]["grams"]), (newer, 220))
        self.assertEqual(self.grams(), 220)

    def test_a_removed_meal_returns_only_from_a_phone_that_saw_the_removal(self):
        first = self.log()
        other = self.connect()
        removal = self.send("entries", MEAL, None, base=first, key=other)["versions"][f"entries/{MEAL}"]
        third = self.connect()
        for base in (first, None):
            self.send("entries", MEAL, meal(), base=base, key=third)
            self.assertIsNone(self.held())
        self.send("entries", MEAL, meal(), base=removal, key=third)
        self.assertEqual(self.grams(), 150)

    def test_the_phone_that_removed_a_meal_can_bring_it_back(self):
        first = self.log()
        self.send("entries", MEAL, None, base=first)
        self.send("entries", MEAL, meal(), base=first)
        self.assertEqual(self.grams(), 150)

    def test_a_long_removed_meal_returns_from_a_phone_that_saw_the_removal(self):
        first = self.log()
        removal = self.send("entries", MEAL, None, base=first)["versions"][f"entries/{MEAL}"]
        self.now += KEEP
        self.store.sweep()
        self.send("entries", MEAL, meal(), base=removal)
        self.assertEqual(self.grams(), 150)

    def test_the_id_of_a_removed_meal_is_kept_after_its_content_is_gone(self):
        first = self.log(words="saffron risotto")
        robin = self.agent()
        self.ok(robin, "comment", entry=MEAL, text="saffron looks good")
        self.send("entries", MEAL, None, base=first)
        self.now += KEEP
        self.store.sweep()
        stored = b"".join(f.read_bytes() for f in self.store.file.parent.iterdir())
        self.assertNotIn(b"saffron", stored)
        answer = self.send("entries", MEAL, meal(), base=first, key=self.connect())
        self.assertIsNone(self.held())
        [kept] = answer["kept"]
        self.assertIsNone(kept["data"])

    def test_the_phone_counting_a_new_food_is_no_correction_and_loses_to_a_newer_write(self):
        first = self.log()
        robin = self.agent()
        added = self.ok(robin, "correct_entry", id=MEAL, version=first, items=[{"name": "papaya", "grams": 100}])
        newer = self.ok(robin, "correct_entry", id=MEAL, version=added["version"],
                        items=[{"name": "papaya", "grams": 120}])["version"]
        late = self.send("entries", MEAL, meal(), base=added["version"], counted=True)
        self.assertEqual(late["kept"][0]["version"], newer)
        counted = self.send("entries", MEAL, meal(grams=120), base=newer, counted=True)
        self.ok(robin, "correct_entry", id=MEAL, version=counted["versions"][f"entries/{MEAL}"], words="papaya bowl")

    # The person's correction, undo and makers

    def test_counting_an_agents_foods_leaves_its_meal_undoable(self):
        robin = self.agent()
        added = self.ok(robin, "add_entry", items=[{"name": "papaya", "grams": 100}])
        self.send("entries", added["id"], meal(rid=added["id"]), base=added["version"], counted=True)
        [did] = self.client.get("/v1/agents", headers=self.phone).json()["did"]
        self.assertTrue(did["undoable"])
        self.assertEqual(self.client.post(f"/v1/changes/{added['change']}/undo", headers=self.phone).status_code, 200)
        self.assertIsNone(self.held(rid=added["id"]))


    def test_what_the_person_corrected_an_agent_changes_only_as_the_yes_card_showed(self):
        first = self.log()
        second = self.send("entries", MEAL, meal(grams=180), base=first)["versions"][f"entries/{MEAL}"]
        robin = self.agent()
        less = {"items": [{"name": "rice", "grams": 90}]}
        refused = self.call(robin, "correct_entry", id=MEAL, version=second, **less)
        self.assertIn("put_card", refused.json()["error"])
        unrelated = self.ok(robin, "put_card", question="Did it taste good?", choices=["Yes", "No"], entry=MEAL)["id"]
        card = self.ok(robin, "put_card", question="May I change the rice?", entry=MEAL, change=less)["id"]
        shown = self.held("cards", card)
        self.assertEqual((shown["choices"], shown["detail"]),
                         (["Yes", "No"], "rice, 4 May 12:30:\nrice 180 g to 90 g"))
        def tried(with_card, **change):
            return self.call(robin, "correct_entry", id=MEAL, version=second, card=with_card, **change).status_code
        self.assertEqual(tried(card, **less), 409)
        for rid in (unrelated, card):
            self.send("cards", rid, {**self.held("cards", rid), "answer": "Yes"}, base=999)
        self.assertEqual(tried(unrelated, **less), 409)
        self.assertEqual(tried(card, items=[{"name": "rice", "grams": 10}]), 409)
        third = self.ok(robin, "correct_entry", id=MEAL, version=second, card=card, **less)["version"]
        self.assertEqual(self.grams(), 90)
        # The yes was for that change of the meal as it then was.
        self.assertEqual(self.call(robin, "correct_entry", id=MEAL, version=third, card=card, **less).status_code, 409)

    def test_a_meal_corrected_before_the_store_first_got_it_is_the_persons(self):
        data = meal(grams=150)
        data["meal"].append({**data["meal"][0], "time": NOON + 60})
        version = self.send("entries", MEAL, data)["versions"][f"entries/{MEAL}"]
        answer = self.call(self.agent(), "correct_entry", id=MEAL, version=version, words="x")
        self.assertIn("corrected", answer.json()["error"])

    def test_a_store_made_before_agents_knows_which_meals_the_person_corrected(self):
        data = meal()
        data["meal"].append({**data["meal"][0], "time": NOON + 60})
        with tempfile.TemporaryDirectory() as folder:
            # The tables as the store first made them.
            old = sqlite3.connect(Path(folder) / "store.sqlite")
            old.executescript("""
                CREATE TABLE keys(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, hash TEXT UNIQUE NOT NULL,
                    created REAL NOT NULL);
                CREATE TABLE records(n INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, id TEXT NOT NULL,
                    data TEXT NOT NULL, deleted REAL, UNIQUE(kind, id));
                CREATE TABLE changes(n INTEGER PRIMARY KEY AUTOINCREMENT,
                    record INTEGER NOT NULL REFERENCES records(n) ON DELETE CASCADE,
                    before TEXT, after TEXT, maker TEXT NOT NULL, at REAL NOT NULL);
            """)
            old.execute("INSERT INTO records(kind, id, data) VALUES('entries', ?, ?)", (MEAL, json.dumps(data)))
            old.commit()
            old.close()
            _, version, corrected = Store(folder).record("entries", MEAL)
            self.assertEqual((version, corrected), (1, True))

    def test_a_counted_meal_the_store_no_longer_has_is_taken_back_with_its_maker(self):
        # What a phone holds after a store is put back from before an agent added a meal.
        data = meal()
        maker = "A9E00000-0000-4000-8000-000000000002"
        data["makerID"] = maker
        data["meal"][0].update(makerID=maker, by="Robin")
        answer = self.send("entries", MEAL, data, base=7, counted=True)
        self.assertEqual((answer["kept"], self.grams()), ([], 150))
        [event] = self.ok(self.agent(), "read_events")["events"]
        self.assertEqual(event["by"], "Robin")

    def test_every_change_names_its_maker_and_can_be_undone(self):
        first = self.log()
        robin = self.agent()
        done = self.ok(robin, "correct_entry", id=MEAL, version=first, items=[{"name": "rice", "grams": 90}])
        self.assertEqual(self.grams(), 90)
        [did] = self.client.get("/v1/agents", headers=self.phone).json()["did"]
        self.assertEqual((did["agent"], did["what"], did["undoable"]),
                         ("Robin", "Corrected a meal: rice 150 g to 90 g", True))
        self.assertEqual(self.call(self.agent("Sam"), "undo", change=done["change"]).status_code, 409)
        self.assertEqual(self.client.post(f"/v1/changes/{done['change']}/undo", headers=self.phone).status_code, 200)
        self.assertEqual(self.grams(), 150)
        # Taking it back is the person's correction.
        version = self.ok(robin, "read_days", **{"from": "2026-05-04", "to": "2026-05-04"})["days"][0]["meals"][0]
        again = self.call(robin, "correct_entry", id=MEAL, version=version["version"],
                          items=[{"name": "rice", "grams": 90}])
        self.assertEqual(again.status_code, 409)

    def test_an_agent_undoes_its_own_newest_change_for_30_days(self):
        robin = self.agent()
        added = self.ok(robin, "add_entry", items=[{"name": "rice", "grams": 100}])
        self.ok(robin, "undo", change=added["change"])
        self.assertIsNone(self.held(rid=added["id"]))
        later = self.ok(robin, "add_entry", items=[{"name": "rice", "grams": 100}])
        self.now += KEEP
        self.assertEqual(self.call(robin, "undo", change=later["change"]).status_code, 409)

    def test_a_meal_an_agent_adds_counts_the_foods_the_diary_knows(self):
        self.log()
        added = self.ok(self.agent(), "add_entry", items=[{"name": "Rice", "grams": 200}, {"name": "papaya", "grams": 90}])
        self.assertEqual(added["not_counted_yet"], ["papaya"])
        self.assertEqual(self.held(rid=added["id"])["values"]["kcal"], 260)

    def test_an_agent_changes_removes_and_offers_blocks(self):
        robin = self.agent()
        blocks = self.ok(robin, "read_blocks")["blocks"]
        protein, sleep = blocks[1], blocks[3]
        self.ok(robin, "change_block", id=protein["id"], version=0, face="trend")
        removed = self.ok(robin, "remove_block", id=sleep["id"], version=0)
        now = {b["id"]: b for b in self.ok(robin, "read_blocks")["blocks"]}
        self.assertEqual((now[protein["id"]]["face"], sleep["id"] in now), ("trend", False))
        self.ok(robin, "undo", change=removed["change"])
        self.assertIn(sleep["id"], [b["id"] for b in self.ok(robin, "read_blocks")["blocks"]])

        def now_version(block):
            return next(b["version"] for b in self.ok(robin, "read_blocks")["blocks"] if b["id"] == block)
        # What the person takes back stays as they left it.
        again = self.ok(robin, "remove_block", id=sleep["id"], version=now_version(sleep["id"]))
        self.assertEqual(self.client.post(f"/v1/changes/{again['change']}/undo", headers=self.phone).status_code, 200)
        refused = self.call(robin, "change_block", id=sleep["id"], version=now_version(sleep["id"]), size=1)
        self.assertEqual(refused.status_code, 409)
        self.assertIn("person", refused.json()["error"])
        offer = self.ok(robin, "offer_block", number="steps", face="pareto")
        card = self.held("cards", offer["id"])
        self.assertEqual((card["choices"], card["block"]["number"], card["by"]), (["Add", "Not now"], "steps", "Robin"))

    # "Agents offer the same descriptions through the interface, as a card."
    def test_an_agent_offers_a_block_of_parts_as_a_card(self):
        robin = self.agent()
        offer = self.ok(robin, "offer_block", parts=["gauge:protein", "left:kcal", "photos"], size=2)
        [record] = [r for r in self.client.get("/v1/records", headers=self.phone).json()["records"]
                    if r["id"] == offer["id"]]
        self.assertEqual(record["data"]["block"],
                         {"face": "parts", "size": 2, "parts": ["gauge:protein", "left:kcal", "photos"]})
        self.assertEqual(record["data"]["question"],
                         "Add this block to Home? Protein gauge, Calories left, Meal photos")

    # "An invalid description from an agent is refused with the reason."
    def test_an_invalid_block_is_refused_with_the_reason(self):
        robin = self.agent()
        for sent, reason in (
                ({}, "one of the two"),
                ({"number": "steps", "parts": ["photos"]}, "one of the two"),
                ({"parts": []}, "1 to 3 parts"),
                ({"parts": ["photos"] * 4}, "1 to 3 parts"),
                ({"parts": ["dial:protein"]}, '"dial:protein" is no part'),
                ({"parts": ["gauge:pulse"]}, '"gauge:pulse" is no part'),
                ({"parts": ["gauge:weight"]}, "Weight has no goal to fill toward"),
                ({"parts": ["note:" + "a" * 141]}, "1 to 140 characters"),
                ({"parts": ["goal", "photos"]}, "stands alone"),
                ({"parts": ["photos", "line:steps", "left:kcal"]}, "Three parts need size 2"),
                ({"parts": ["photos"], "face": "trend"}, "face belongs to a number block")):
            with self.subTest(sent=sent):
                self.assertIn(reason, self.call(robin, "offer_block", **sent).json()["error"])

    def test_a_removed_goal_band_is_saved_as_off_and_undo_brings_it_back(self):
        robin = self.agent()
        goal = self.ok(robin, "read_blocks")["blocks"][0]
        self.assertEqual(goal["parts"], ["goal"])
        removed = self.ok(robin, "remove_block", id=goal["id"], version=0)
        self.assertIsNone(self.block(robin, goal["id"]))
        self.assertEqual(self.held("blocks", goal["id"])["face"], "off")
        [did] = self.client.get("/v1/agents", headers=self.phone).json()["did"]
        self.assertEqual(did["what"], "Removed a block: Your goal")
        self.client.post(f"/v1/changes/{removed['change']}/undo", headers=self.phone)
        self.assertEqual(self.block(robin, goal["id"])["face"], "parts")

    def block(self, agent, rid):
        return next((b for b in self.ok(agent, "read_blocks")["blocks"] if b["id"] == rid), None)

    def test_undo_gives_back_a_first_block_an_agent_changed_or_removed(self):
        robin = self.agent()
        first = self.ok(robin, "read_blocks")["blocks"][1]
        changed = self.ok(robin, "change_block", id=first["id"], version=0, face="trend")
        [did] = self.client.get("/v1/agents", headers=self.phone).json()["did"]
        self.assertEqual(did["what"], "Changed a block: Protein")
        self.client.post(f"/v1/changes/{changed['change']}/undo", headers=self.phone)
        self.assertEqual(self.block(robin, first["id"])["face"], "today")
        second = self.ok(robin, "read_blocks")["blocks"][2]
        removed = self.ok(robin, "remove_block", id=second["id"], version=0)
        self.assertIsNone(self.block(robin, second["id"]))
        self.client.post(f"/v1/changes/{removed['change']}/undo", headers=self.phone)
        self.assertEqual(self.block(robin, second["id"])["face"], "today")

    def test_a_first_block_the_person_changed_before_connecting_stays(self):
        rid = "00000000-0000-0000-0001-000000000000"
        block = {"id": rid, "number": "protein", "face": "trend", "size": 2, "parts": [], "widget": False}
        version = self.send("blocks", rid, block)["versions"][f"blocks/{rid}"]
        answer = self.call(self.agent(), "change_block", id=rid, version=version, size=1)
        self.assertIn("The person changed this block", answer.json()["error"])

    def test_the_list_of_what_agents_did_names_every_part_that_changed(self):
        robin = self.agent()
        added = self.ok(robin, "add_entry", items=[{"name": "rice", "grams": 100}, {"name": "egg", "grams": 50}],
                        time="2026-05-04T12:30+00:00")
        self.ok(robin, "correct_entry", id=added["id"], version=added["version"], share=0.5, words="half of it",
                time="2026-05-04T13:00+00:00",
                items=[{"name": "rice", "grams": 90}, {"name": "papaya", "grams": 80}])
        note = self.ok(robin, "comment", entry=added["id"], text="Nice.")
        self.ok(robin, "undo", change=note["change"])
        did = [d["what"] for d in self.client.get("/v1/agents", headers=self.phone).json()["did"]]
        self.assertEqual(did[0], "Took back a comment: Nice.")
        self.assertEqual(did[2], "Corrected a meal: rice 100 g to 90 g, took out egg, added papaya 80 g, "
                                 "eaten 1× to 0.5×, time 4 May 12:30 to 4 May 13:00, words “” to “half of it”")

    def test_an_agent_reads_no_other_agents_card(self):
        card = self.ok(self.agent(), "put_card", question="Did you train?")["id"]
        sam = self.agent("Sam")
        self.assertEqual(self.call(sam, "read_card", id=card).status_code, 409)
        self.assertNotIn("Did you train", json.dumps(self.ok(sam, "read_events")))

    def test_events_since_a_mark_hold_only_what_is_new(self):
        self.log()
        robin = self.agent()
        mark = self.ok(robin, "read_events")["mark"]
        self.assertEqual(self.ok(robin, "read_events", since=mark)["events"], [])
        self.send("entries", MEAL, None)
        [event] = self.ok(robin, "read_events", since=mark)["events"]
        self.assertEqual((event["what"], event["kind"], event["id"]), ("removed", "entries", MEAL))

    # MCP

    def test_the_handshake_carries_the_instructions_and_one_guide_lists_every_tool(self):
        robin = self.agent()
        hello = self.mcp(robin, "initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                              "clientInfo": {"name": "made-up", "version": "1"}}).json()["result"]
        self.assertIn("healthr://guide", hello["instructions"])
        resource = self.mcp(robin, "resources/list").json()["result"]["resources"][0]
        guide = self.mcp(robin, "resources/read", {"uri": resource["uri"]}).json()["result"]["contents"][0]["text"]
        listed = [t["name"] for t in self.mcp(robin, "tools/list").json()["result"]["tools"]]
        for name in listed:
            self.assertIn(f"### {name}", guide)
        self.assertEqual(sorted(listed), sorted(TOOLS))
        refused = self.mcp(robin, "tools/call", {"name": "read_card", "arguments": {"id": "none"}}).json()["result"]
        self.assertEqual((refused["isError"], "put_card" in refused["content"][0]["text"]), (True, True))

    def test_a_browser_cannot_call(self):
        answer = self.mcp({**self.agent(), "Origin": "null"}, "tools/list")
        self.assertEqual(answer.status_code, 403)

    # Wake

    def listen(self, status=204, location=None):
        got = []
        done = threading.Event()

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                got.append((self.path, self.headers, self.rfile.read(int(self.headers.get("Content-Length") or 0))))
                self.send_response(status)
                if location:
                    self.send_header("Location", location)
                self.end_headers()
                done.set()

            do_GET = do_POST

            def log_message(self, *args):
                pass

        server = http.server.HTTPServer(("localhost", 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        address = urllib.parse.urlunsplit(("http", f"localhost:{server.server_port}", "/wake", "", ""))
        return address, got, done

    def test_something_new_wakes_the_agent_with_a_signed_request_and_no_content(self):
        address, got, done = self.listen()
        answer = self.client.post("/v1/agents", json={"name": "Robin", "wake": address}, headers=self.phone).json()
        self.log(words="saffron risotto")
        self.assertTrue(done.wait(5))
        [(path, headers, body)] = got
        signed = headers["X-Healthr-Timestamp"].encode() + b"." + body
        expected = "v1=" + hmac.new(answer["wake_secret"].encode(), signed, hashlib.sha256).hexdigest()
        self.assertEqual((path, body, headers["X-Healthr-Signature"]), ("/wake", b"{}", expected))

    def test_a_wake_follows_no_redirect(self):
        address, got, _ = self.listen(status=302, location="/elsewhere")
        with self.assertLogs(level="WARNING"):
            send_wake(address, "made-up")
        self.assertEqual([path for path, _, _ in got], ["/wake"])

    def test_health_numbers_alone_wake_no_agent_without_the_right(self):
        address, got, done = self.listen()
        self.agent(wake=address)
        self.send("health", "2026-05-04", {"day": "2026-05-04", "complete": True, "values": {"steps": 10}})
        self.assertFalse(done.wait(0.5))
        self.assertEqual(got, [])

    def test_a_wake_address_is_this_computer_or_https(self):
        address = urllib.parse.urlunsplit(("http", "example.test", "/wake", "", ""))
        answer = self.client.post("/v1/agents", json={"name": "Robin", "wake": address}, headers=self.phone)
        self.assertEqual(answer.status_code, 422)


if __name__ == "__main__":
    unittest.main()
