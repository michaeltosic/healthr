"""Intents are those of the task "build the home store": no loss or doubles, one-time codes, keys that can be
switched off, undo, and removal of every copy after 30 days. Meals are invented."""
import tempfile
import unittest
import uuid

from fastapi.testclient import TestClient

from healthr_store import CODE_LIFE, DAY, KEEP, MAX_BODY, Store, create_app


def meal(rid, words):
    return {"kind": "entries", "id": rid, "data": {"id": rid, "kind": "meal", "words": words, "values": {"kcal": 310}}}


class StoreTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder, self.now = folder.name, 1_800_000_000.0
        self.store = Store(self.folder, clock=lambda: self.now)
        self.client = TestClient(create_app(self.store))
        self.phone = self.connect()

    def connect(self):
        answer = self.client.post("/v1/pair", json={"code": self.store.new_code(), "name": "phone"})
        return {"Authorization": "Bearer " + answer.json()["key"]}

    def send(self, *records, key=None):
        return self.client.post("/v1/records", json={"records": list(records)}, headers=key or self.phone)

    def held(self):
        records = self.client.get("/v1/records", headers=self.phone).json()["records"]
        return [{name: record[name] for name in ("kind", "id", "data")} for record in records]

    def bytes_on_disk(self):
        return b"".join(file.read_bytes() for file in self.store.file.parent.iterdir())

    def test_a_repeated_send_adds_nothing_and_keeps_the_order(self):
        first, second = meal(str(uuid.uuid4()), "oat porridge"), meal(str(uuid.uuid4()), "lentil soup")
        self.send(first, second)
        self.assertEqual(self.send(first, second).json()["changes"], [])
        first["data"]["words"] = "oat porridge with banana"
        self.send(first)
        self.assertEqual(self.held(), [first, second])

    def test_one_bad_record_keeps_the_whole_batch_out(self):
        answer = self.send(meal("a", "toast"), {"kind": "photos", "id": "b", "data": {}})
        self.assertEqual(answer.status_code, 422)
        self.assertEqual(self.held(), [])

    def test_a_code_works_once_and_expires(self):
        code = self.store.new_code()
        body = {"code": code, "name": "phone"}
        self.assertEqual(self.client.post("/v1/pair", json=body).status_code, 200)
        self.assertEqual(self.client.post("/v1/pair", json=body).status_code, 403)
        body["code"] = self.store.new_code()
        self.now += CODE_LIFE
        self.assertEqual(self.client.post("/v1/pair", json=body).status_code, 403)

    def test_without_a_key_or_with_a_switched_off_key_nothing_is_read_or_written(self):
        key_id = self.store.keys()[0][0]
        self.assertEqual(self.client.get("/v1/records").status_code, 401)
        self.assertEqual(self.send(meal("a", "toast"), key={"Authorization": "Bearer guess"}).status_code, 401)
        self.assertTrue(self.store.revoke(key_id))
        for answer in (self.send(meal("a", "toast")), self.client.get("/v1/records", headers=self.phone),
                       self.client.post("/v1/changes/1/undo", headers=self.phone)):
            self.assertEqual(answer.status_code, 401)

    def test_the_database_holds_no_code_or_key(self):
        code = self.store.new_code()
        stored = self.bytes_on_disk()
        self.assertNotIn(code.encode(), stored)
        self.assertNotIn(self.phone["Authorization"].split()[1].encode(), stored)

    def test_a_large_body_is_refused(self):
        answer = self.client.post("/v1/records", content=b" " * (MAX_BODY + 1), headers=self.phone)
        self.assertEqual(answer.status_code, 413)

    def test_a_maker_undoes_only_their_own_newest_change(self):
        [added] = self.send(meal("a", "rice and beans")).json()["changes"]
        [removed] = self.send({"kind": "entries", "id": "a", "data": None}).json()["changes"]
        other = self.connect()
        self.assertEqual(self.client.post(f"/v1/changes/{removed}/undo", headers=other).status_code, 409)
        self.assertEqual(self.client.post(f"/v1/changes/{added}/undo", headers=self.phone).status_code, 409)
        self.assertEqual(self.client.post(f"/v1/changes/{removed}/undo", headers=self.phone).status_code, 200)
        self.assertEqual(self.held(), [meal("a", "rice and beans")])

    def test_a_removed_meal_leaves_every_copy_after_30_days(self):
        self.send(meal("a", "saffron risotto"), meal("b", "plain yoghurt"))
        self.send(meal("a", "saffron risotto with peas"))
        self.send({"kind": "entries", "id": "a", "data": None})
        self.now += KEEP - 1
        self.store.sweep()
        self.assertIn(b"saffron risotto", self.bytes_on_disk())
        self.now += 1
        self.store.sweep()
        self.assertNotIn(b"saffron", self.bytes_on_disk())
        self.assertEqual(self.held(), [meal("b", "plain yoghurt")])

    def test_time_offline_counts_towards_the_30_days(self):
        self.send(meal("a", "saffron risotto"))
        self.send({"kind": "entries", "id": "a", "data": None, "removed": self.now - 31 * DAY})
        self.assertNotIn(b"saffron", self.bytes_on_disk())


if __name__ == "__main__":
    unittest.main()
