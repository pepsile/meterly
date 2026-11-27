import json
import tempfile
import unittest
from datetime import date, datetime
from pathlib import Path
from unittest import mock

try:
    from .test_codex_limits import USAGE
except ImportError:
    from test_codex_limits import USAGE


class DashboardCacheTests(unittest.TestCase):
    def test_store_prewarms_once_after_pending_refreshes_finish(self):
        root = Path(__file__).resolve().parents[1]
        source = (root / "Tokei" / "Sources" / "Tokei" / "main.swift").read_text()

        self.assertRegex(
            source,
            r"if !(?:self\.)?refreshPending && !(?:self\.)?dashboardPrewarmStarted\s*\{\s*"
            r"(?:self\.)?dashboardPrewarmStarted = true\s*"
            r"DashboardRepository\.shared\.load\(\.all, force: true\)",
        )

    def test_dashboard_days_are_cached_only_when_changed(self):
        cache = {"_dirty": False}
        days = {"2026-07-16": {"tokens": 321, "sessions": {"session-1"}}}

        USAGE._cache_dashboard_days(cache, USAGE._GEMINI_DAYS_CACHE_KEY, days)
        self.assertEqual(cache[USAGE._GEMINI_DAYS_CACHE_KEY]["2026-07-16"]["tokens"], 321)
        self.assertEqual(cache[USAGE._GEMINI_DAYS_CACHE_KEY]["2026-07-16"]["sessions"], ["session-1"])
        self.assertTrue(cache["_dirty"])

        cache["_dirty"] = False
        USAGE._cache_dashboard_days(cache, USAGE._GEMINI_DAYS_CACHE_KEY, days)
        self.assertFalse(cache["_dirty"])


    def test_legacy_ledger_and_scan_cache_exclude_removed_tools(self):
        day = "2026-01-01"
        ledger = {"tools": {
            "pi": {day: {"in": 10, "out": 2, "cost": 1.5, "projects": ["retained"]}},
            "grok": {day: {"in": 900, "cost": 100, "projects": ["old"]}},
        }}
        cache = {"_grok_dashboard_days": {day: {"in": 900, "cost": 100}}}
        with mock.patch.object(USAGE, "_load_ledger", return_value=ledger):
            daily = USAGE.build_daily_costs(refresh=False, _cache=cache)
            wrapped = USAGE.build_wrapped(refresh=False, _cache=cache)
        self.assertEqual(daily["daily"][0]["tokens"], 12)
        self.assertEqual(daily["daily"][0]["total"], 1.5)
        self.assertNotIn("grok", daily["daily"][0])
        self.assertEqual(wrapped["total_tokens"], 12)
        self.assertEqual(wrapped["peak_days"][0]["projects"], ["retained"])

    def test_valid_cache_is_loaded_once_without_rescanning(self):
        cache = {"v": USAGE._SCAN_CACHE_VERSION, "_dirty": False}
        with mock.patch.object(USAGE, "_load_scan_cache", return_value=cache) as loader, \
             mock.patch.object(USAGE, "compute") as compute:
            payload = USAGE.build_dashboard("all")

        loader.assert_called_once()
        compute.assert_not_called()
        self.assertEqual(payload["daily"], [])
        self.assertEqual(payload["models"], [])
        self.assertEqual(payload["wrapped"]["period"], "all")

    def test_missing_cache_triggers_one_fallback_scan(self):
        missing = {"v": USAGE._SCAN_CACHE_VERSION, "_dirty": True}
        ready = {"v": USAGE._SCAN_CACHE_VERSION, "_dirty": False}
        with mock.patch.object(USAGE, "_load_scan_cache", side_effect=[missing, ready]) as loader, \
             mock.patch.object(USAGE, "compute") as compute:
            payload = USAGE.build_dashboard("30d")

        self.assertEqual(loader.call_count, 2)
        compute.assert_called_once_with()
        self.assertEqual(payload["daily"], [])
        self.assertEqual(payload["wrapped"]["period"], "30d")

    def test_scan_cache_is_written_atomically_as_valid_json(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache_path = Path(tmp) / "scan-cache.json"
            cache = {
                "v": USAGE._SCAN_CACHE_VERSION,
                "_keys": set(),
                "_dirty": True,
                "sentinel": "x" * 100_000,
            }
            with mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(cache_path)), \
                 mock.patch.object(
                     USAGE.json, "dump",
                     side_effect=AssertionError("cache should use one encoded write"),
                 ):
                USAGE._save_scan_cache(cache)
                stored, _ = USAGE._read_scan_cache_file()
                leftovers = [p.name for p in Path(USAGE._scan_shard_dir()).iterdir()
                             if p.name.startswith(".")]

        self.assertEqual(stored["v"], USAGE._SCAN_CACHE_VERSION)
        self.assertEqual(len(stored["sentinel"]), 100_000)
        self.assertEqual(leftovers, [], "临时文件都应已原子替换或清理")


if __name__ == "__main__":
    unittest.main()
