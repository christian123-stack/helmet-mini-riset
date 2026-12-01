import unittest
from unittest.mock import patch

from bson import ObjectId
from fastapi import HTTPException

import main


class FakeCursor:
    def __init__(self, documents):
        self.documents = documents

    def sort(self, *_):
        return self

    def limit(self, count):
        return self.documents[:count]


class FakeCollection:
    def __init__(self, document):
        self.document = document

    def update_one(self, query, update):
        if query["_id"] != self.document["_id"]:
            return type("Result", (), {"matched_count": 0})()

        deleted_at_exists = "deleted_at" in self.document
        expected_exists = query.get("deleted_at", {}).get("$exists")
        if expected_exists is not None and deleted_at_exists != expected_exists:
            return type("Result", (), {"matched_count": 0})()

        self.document.update(update.get("$set", {}))
        for field in update.get("$unset", {}):
            self.document.pop(field, None)
        return type("Result", (), {"matched_count": 1})()

    def find(self, query, _projection):
        if query == {"deleted_at": {"$exists": False}}:
            documents = [] if "deleted_at" in self.document else [self.document]
        else:
            documents = [self.document]
        return FakeCursor(documents)


class DeleteRestoreTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.record_id = ObjectId("65a000000000000000000001")
        self.document = {
            "_id": self.record_id,
            "lokasi": "Lokasi uji",
            "foto": b"evidence",
        }
        self.collection = FakeCollection(self.document)
        self.original_api_key = main.APP_API_KEY
        main.APP_API_KEY = "test-api-key"
        self.collection_patch = patch.object(
            main, "get_collection", return_value=self.collection
        )
        self.collection_patch.start()
        self.threadpool_patch = patch.object(
            main, "run_in_threadpool", side_effect=self._run_in_threadpool
        )
        self.threadpool_patch.start()

    def tearDown(self):
        self.threadpool_patch.stop()
        self.collection_patch.stop()
        main.APP_API_KEY = self.original_api_key

    async def _run_in_threadpool(self, function, *args, **kwargs):
        return function(*args, **kwargs)

    async def test_delete_and_restore_preserve_record_and_evidence(self):
        deleted = await main.delete_helmet_violation(
            str(self.record_id), "test-api-key"
        )
        self.assertEqual(deleted["status"], "deleted")
        self.assertIn("deleted_at", self.document)
        active_items = await main.list_helmet_violations(100, "test-api-key")
        self.assertEqual(active_items["items"], [])

        restored = await main.restore_helmet_violation(
            str(self.record_id), "test-api-key"
        )
        self.assertEqual(restored["status"], "restored")
        self.assertNotIn("deleted_at", self.document)
        self.assertEqual(self.document["foto"], b"evidence")
        active_items = await main.list_helmet_violations(100, "test-api-key")
        self.assertEqual(len(active_items["items"]), 1)

    async def test_duplicate_delete_returns_not_found(self):
        await main.delete_helmet_violation(str(self.record_id), "test-api-key")
        with self.assertRaises(HTTPException) as error:
            await main.delete_helmet_violation(str(self.record_id), "test-api-key")
        self.assertEqual(error.exception.status_code, 404)


if __name__ == "__main__":
    unittest.main()
