import json
import sqlite3
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE


class ZCodeTests(unittest.TestCase):
    def create_zcode_db(self, path, created):
        connection = sqlite3.connect(path)
        connection.execute("""
            CREATE TABLE model_usage (
                id TEXT PRIMARY KEY, session_id TEXT, model_id TEXT,
                input_tokens INTEGER, output_tokens INTEGER, reasoning_tokens INTEGER,
                cache_creation_input_tokens INTEGER, cache_read_input_tokens INTEGER,
                started_at INTEGER, completed_at INTEGER
            )
        """)
        connection.execute(
            "INSERT INTO model_usage VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            ("req-1", "z-session", "GLM-5.2", 100, 20, 5, 10, 30, created, created),
        )
        connection.commit()
        connection.close()

    def test_sqlite_sources_split_tokens_cache_and_feed_dashboard(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            created = int(datetime.now().astimezone().replace(minute=0, second=0, microsecond=0).timestamp() * 1000)
            zcode_db = root / "zcode.sqlite"
            self.create_zcode_db(zcode_db, created)

            old_zcode = USAGE.ZCODE_DB
            USAGE.ZCODE_DB = str(zcode_db)
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            try:
                zcode = USAGE.scan_zcode(USAGE.range_bounds(), cache)
                with mock.patch.object(USAGE, "_scan_zcode_database",
                                       side_effect=AssertionError("ZCode database was rescanned")):
                    USAGE.scan_zcode(USAGE.range_bounds(), cache)
            finally:
                USAGE.ZCODE_DB = old_zcode

            cache_path = root / "scan-cache.json"
            cache_path.write_text(json.dumps({
                "v": USAGE._SCAN_CACHE_VERSION,
                "zcode": cache["zcode"],
            }), encoding="utf-8")
            old_cache = USAGE._SCAN_CACHE_FILE
            USAGE._SCAN_CACHE_FILE = str(cache_path)
            try:
                daily = USAGE.build_daily_costs("30d", refresh=False)
                wrapped = USAGE.build_wrapped("30d", refresh=False)
            finally:
                USAGE._SCAN_CACHE_FILE = old_cache

        zrange = zcode["ranges"]["all"]
        self.assertEqual(zrange["in"], 60)
        self.assertEqual(zrange["out"], 15)
        self.assertEqual(zrange["reason"], 5)
        self.assertEqual(zrange["cr"], 30)
        self.assertEqual(zrange["cw"], 10)
        self.assertEqual(USAGE.token_total(zrange), 120)
        self.assertEqual(zrange["sessions"], {"z-session"})
        glm_price = USAGE._raw_price(USAGE._pricing_id("GLM-5.2"))
        expected_zcode_cost = (60 * glm_price["in"] + 20 * glm_price["out"]
                               + 30 * glm_price["cache_read"] + 10 * glm_price["cache_write"]) / 1_000_000
        self.assertAlmostEqual(zrange["cost"], expected_zcode_cost, places=12)

        self.assertEqual(daily["daily"][0]["tokens"], 120)
        self.assertEqual({model["tool"] for model in daily["models"]}, {"zcode"})
        self.assertEqual(wrapped["total_tokens"], 120)
        self.assertEqual(sum(wrapped["hours"]), 120)

    def test_zcode_cache_v2_refreshes_to_v3_with_includes_wait(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            now_ms = int(datetime.now().astimezone().timestamp() * 1000)
            zcode_db = root / "zcode.sqlite"
            connection = sqlite3.connect(zcode_db)
            connection.execute("""
                CREATE TABLE model_usage (
                    id TEXT PRIMARY KEY, session_id TEXT, model_id TEXT,
                    input_tokens INTEGER, output_tokens INTEGER, reasoning_tokens INTEGER,
                    cache_creation_input_tokens INTEGER, cache_read_input_tokens INTEGER,
                    started_at INTEGER, completed_at INTEGER
                )
            """)
            connection.execute(
                "INSERT INTO model_usage VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                ("req-wait", "z-session", "GLM-5.2", 100, 400, 100, 0, 0, now_ms - 4000, now_ms),
            )
            connection.commit()
            connection.close()

            cache_key = "db:" + str(zcode_db.resolve())
            cache = {
                "v": USAGE._SCAN_CACHE_VERSION,
                "zcode": {
                    cache_key: {
                        "sig": USAGE._sqlite_signature(str(zcode_db)),
                        "days": {},
                        "version": 2,
                    },
                },
            }
            old_zcode = USAGE.ZCODE_DB
            USAGE.ZCODE_DB = str(zcode_db)
            try:
                result = USAGE.scan_zcode(USAGE.range_bounds(), cache)
            finally:
                USAGE.ZCODE_DB = old_zcode

            self.assertEqual(cache["zcode"][cache_key]["version"], 3)
            perf = USAGE._perf_summary(result["ranges"]["all"]["perf"])
            self.assertEqual(perf["tps"], 100.0)
            self.assertEqual(perf["en"], 1)


if __name__ == "__main__":
    unittest.main()
