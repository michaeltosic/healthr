"""The task "give agents the goal, the day and a way to write back": one call reads the day, a plate is counted as
the iPhone would count it, and each of three writes needs a right that starts off, names its maker, replaces that
maker's earlier one and can be undone. A goal counts only once the person confirms it. Meals are invented."""
import datetime as dt
import json
import unittest
from pathlib import Path
from unittest import mock

import healthr_food
# The module, not its class: a test case imported by name would run all its tests a second time.
import test_agents
from test_agents import MEAL, PHONE, meal

CASES = json.loads((Path(__file__).resolve().parent.parent / "healthrTests" / "advice_cases.json").read_text())
GOAL = {"kcal": 1900.0, "protein": 110.0, "carbs": 240.0, "fat": 55.0}
# 2001-01-01 in Unix time, where Swift starts counting.
APPLE = 978_307_200


def swift(moment):
    return moment.timestamp() - APPLE


class SameAsTheApp(unittest.TestCase):
    def test_the_shared_plates_give_the_app_its_advice(self):
        table = healthr_food.table()
        for case in CASES["plates"]:
            plate = {"share": 1, "items": [{**i, "food": table.match(i["name"])} for i in case["items"]]}
            said = healthr_food.advice(plate, CASES["goal"], case["eaten"], case["meals"])
            self.assertEqual(said["line"], case["line"], case["name"])
            self.assertEqual([f"{s['title']}: {s['changes']}" for s in said["suggestions"]], case["suggestions"],
                             case["name"])

    def test_the_shared_days_give_the_app_its_meal_times(self):
        today = dt.date(2027, 1, 18)

        def at(day, clock):
            return dt.datetime.combine(today + dt.timedelta(days=day), dt.time.fromisoformat(clock), dt.timezone.utc)

        for case in CASES["mealTimes"]:
            eaten, now = [at(e["day"], e["time"]) for e in case["eaten"]], at(0, case["now"])
            usual = [f"{m // 60:02d}:{m % 60:02d}" for m in healthr_food.usual_times(eaten, today)]
            self.assertEqual(usual, case["usual"], case["name"])
            self.assertEqual(healthr_food.meals_to_come(eaten, now), case["toCome"], case["name"])
            coming = healthr_food.next_meal(eaten, now)
            self.assertEqual((coming["meal"], coming["at"]),
                             (case["next"]["meal"], at(case["next"]["day"], case["next"]["time"])), case["name"])


class Day(unittest.TestCase):
    Door = test_agents.Agents
    setUp, connect, agent, switch, number, call, ok, send, held, mcp = (
        Door.setUp, Door.connect, Door.agent, Door.switch, Door.number, Door.call, Door.ok, Door.send, Door.held,
        Door.mcp)

    NOW = dt.datetime(2026, 5, 4, 12, 0, tzinfo=dt.timezone.utc)

    def clock(self):
        now = self.NOW

        class Fixed(dt.datetime):
            @classmethod
            def now(cls, zone=None):
                return now.astimezone(zone)

        patcher = mock.patch("healthr_agents.dt.datetime", Fixed)
        patcher.start()
        self.addCleanup(patcher.stop)

    def diary(self, goal=True):
        """A goal and an invented breakfast of 373 kcal at 08:05 on the day the clock shows."""
        self.clock()
        self.store.time_zone("UTC")
        breakfast = meal(when=swift(self.NOW.replace(hour=8, minute=5)))
        breakfast["values"] = {"kcal": 373.0, "protein": 17.0, "carbs": 54.0, "fat": 8.0}
        self.send("entries", MEAL, breakfast)
        if goal:
            gid = "0E000000-0000-4000-8000-000000000001"
            self.send("goals", gid, {"id": gid, "areaID": "00000000-0000-0000-0000-000000000001", "values": GOAL,
                                     "makerID": PHONE, "from": swift(self.NOW - dt.timedelta(days=3))})

    def writer(self, name="Robin"):
        headers = self.agent(name)
        for right in ("goals", "advice", "insights"):
            self.switch(name, right, True)
        return headers

    def card(self, rid):
        return self.held("cards", rid)

    def test_one_call_gives_the_goal_the_day_what_is_left_and_the_next_meal(self):
        self.diary()
        day = self.ok(self.agent(), "today")
        self.assertEqual(day["goal"], {"kcal": 1900, "protein": 110, "carbs": 240, "fat": 55})
        self.assertEqual(day["left"], {"kcal": 1527, "protein": 93, "carbs": 186, "fat": 47})
        self.assertEqual([m["items"][0]["name"] for m in day["meals"]], ["rice"])
        # Lunch, snack and dinner share what is left.
        self.assertEqual(day["next_meal"], {"meal": "lunch", "at": "2026-05-04T12:30+00:00",
                                            "carries": {"kcal": 509, "protein": 31, "carbs": 62, "fat": 16}})

    def test_a_day_without_a_goal_says_so(self):
        self.diary(goal=False)
        day = self.ok(self.agent(), "today")
        self.assertEqual((day["goal"], day["left"], day["next_meal"]["carries"]), (None, None, None))

    def test_a_plate_gets_the_totals_gaps_and_suggestions_of_the_app(self):
        self.diary()
        lunch = CASES["plates"][0]
        said = self.ok(self.agent(), "plate_check", items=lunch["items"])
        self.assertEqual(said["line"], lunch["line"])
        self.assertEqual([f"{s['title']}: {s['changes']}" for s in said["suggestions"]], lunch["suggestions"])
        # 655 kcal and 35 g of fat on the plate, against 509 and 16 for this meal.
        self.assertEqual((said["totals"]["kcal"], said["gaps"]["kcal"], said["gaps"]["fat"]), (655, 146, 19))
        self.assertIsNone(self.held(rid="nothing"))

    def test_the_three_writes_need_rights_that_start_off(self):
        self.diary()
        robin = self.agent()
        for tool, args, switch in (("propose_goal", {"kcal": 1900, "protein": 140, "carbs": 210, "fat": 55},
                                    "Propose goals"),
                                   ("write_advice", {"text": "Lentils tonight."}, "Write advice"),
                                   ("write_insight", {"text": "Breakfast helps."}, "Write insights")):
            answer = self.call(robin, tool, **args)
            self.assertEqual(answer.status_code, 403, tool)
            self.assertIn(f"switch on “{switch}”", answer.json()["error"])

    def test_a_proposed_goal_waits_for_the_person(self):
        self.diary()
        done = self.ok(self.writer(), "propose_goal", kcal=1900, protein=140, carbs=210, fat=55, reason="More protein.")
        card = self.card(done["id"])
        self.assertEqual((card["by"], card["choices"], card["goal"]["protein"]),
                         ("Robin", ["Set goal", "Not now"], 140))
        self.assertIn("Now: 1,900\u00a0kcal, 110\u00a0g protein", card["detail"])
        self.assertEqual(self.ok(self.agent("Sam"), "today")["goal"]["protein"], 110)

    def test_a_goal_whose_macros_miss_its_energy_is_refused_with_the_sum(self):
        self.diary()
        answer = self.call(self.writer(), "propose_goal", kcal=1900, protein=200, carbs=300, fat=80)
        self.assertEqual(answer.status_code, 409)
        self.assertIn("2720 kcal", answer.json()["error"])

    def test_advice_names_its_maker_its_meal_and_stays_plain_and_short(self):
        self.diary()
        robin = self.writer()
        done = self.ok(robin, "write_advice", text="  Lentils\n**tonight**\x07 ")
        card = self.card(done["id"])
        self.assertEqual((card["by"], card["result"], card["mealTime"]),
                         ("Robin", "Lentils **tonight**", swift(self.NOW.replace(minute=30))))
        self.assertEqual(done["for"], {"meal": "lunch", "at": "2026-05-04T12:30+00:00"})
        self.assertEqual(self.call(robin, "write_advice", text="x" * 201).status_code, 422)

    def test_each_write_replaces_that_makers_earlier_one_and_undo_brings_it_back(self):
        self.diary()
        robin, sam = self.writer(), self.writer("Sam")
        for tool, first, second, field in (("write_advice", {"text": "One."}, {"text": "Two."}, "result"),
                                           ("write_insight", {"text": "One."}, {"text": "Two."}, "result"),
                                           ("propose_goal", {"kcal": 1900, "protein": 140, "carbs": 210, "fat": 55},
                                            {"kcal": 2000, "protein": 140, "carbs": 225, "fat": 60}, "detail")):
            earlier = self.ok(robin, tool, **first)
            before = self.card(earlier["id"])[field]
            other = self.ok(sam, tool, **first)
            later = self.ok(robin, tool, **second)
            self.assertEqual(later["id"], earlier["id"], tool)
            self.assertNotEqual(other["id"], earlier["id"], tool)
            self.assertNotEqual(self.card(later["id"])[field], before, tool)
            self.ok(robin, "undo", change=later["change"])
            self.assertEqual(self.card(earlier["id"])[field], before, tool)

    def test_an_insight_keeps_its_block(self):
        self.diary()
        done = self.ok(self.writer(), "write_insight", text="Protein at breakfast helps.",
                       block={"number": "protein", "face": "trend"})
        self.assertEqual(self.card(done["id"])["block"], {"number": "protein", "face": "trend", "size": 2})

    def test_the_list_of_what_agents_did_says_what_was_written(self):
        self.diary()
        robin = self.writer()
        self.ok(robin, "write_advice", text="Lentils tonight.")
        self.ok(robin, "propose_goal", kcal=1900, protein=140, carbs=210, fat=55)
        did = [d["what"] for d in self.client.get("/v1/agents", headers=self.phone).json()["did"]]
        self.assertEqual(did[:2], ["Proposed a goal: 1,900 kcal a day, 140 g protein, 210 g carbs, 55 g fat",
                                   "Wrote advice: Lentils tonight."])

    def test_the_skills_are_resources_and_addresses(self):
        robin = self.agent()
        listed = self.mcp(robin, "resources/list").json()["result"]["resources"]
        self.assertEqual([r["uri"] for r in listed],
                         ["healthr://guide", "healthr://skills/advise-before-a-meal", "healthr://skills/cards-and-blocks",
                          "healthr://skills/find-a-health-pattern", "healthr://skills/log-a-meal",
                          "healthr://skills/set-a-goal", "healthr://skills/write-an-insight"])
        for resource in listed[1:]:
            text = self.mcp(robin, "resources/read", {"uri": resource["uri"]}).json()["result"]["contents"][0]["text"]
            name = resource["uri"].rsplit("/", 1)[1]
            self.assertIn(f"name: {name}", text)
            self.assertEqual(self.client.get(f"/v1/agent/skills/{name}", headers=robin).text, text)
        self.assertEqual(self.client.get("/v1/agent/skills/set-a-goal").status_code, 401)
        # One read of the guide is enough: a fresh agent has at most 8 calls for the day and its three writes.
        guide = self.client.get("/v1/agent/guide", headers=robin).text
        for heading in ("Advise before a meal", "Set a goal with the person", "Write an insight"):
            self.assertIn(f"### {heading}\n\n1. Call", guide)

    def test_a_refused_change_of_number_points_to_offer_block(self):
        robin = self.agent()
        first = self.ok(robin, "read_blocks")["blocks"][0]
        answer = self.call(robin, "change_block", id=first["id"], version=first.get("version", 0))
        self.assertIn("offer_block", answer.json()["error"])

if __name__ == "__main__":
    unittest.main()
