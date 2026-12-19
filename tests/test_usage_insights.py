import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime
from unittest.mock import patch

from test_codex_limits import SCRIPT, USAGE as u


class InsightsTests(unittest.TestCase):
    def build(self, tools, cache=None, peers=()):
        with patch.object(u, "_load_json", return_value={"v": u._LEDGER_VERSION, "tools": tools}), \
             patch.object(u, "_read_scan_cache_file", return_value=(cache or {}, False)), \
             patch.object(u, "_sync_peer_snapshots", return_value=peers), \
             patch.object(u, "compute", side_effect=AssertionError), \
             patch.object(u, "_load_tokei_config", return_value={"device_id": "mine"}):
            return u.build_insights()

    def test_accounting(self):
        day = "2026-12-01"
        codex = {"in": 10, "cr": 90, "out": 20, "reason": 12, "cost": 1}
        perf = {"m": {"n": 1, "o": 20, "g": 2, "th": {"5": 1}}}
        tools = {"codex": {day: {"models": {"m": codex}, "perf": perf}},
                 "gemini": {day: {"models": {"g": {"in": 100, "cached": 90,
                             "out": 8, "thoughts": 12, "cost": 1}}}}}
        peer = {"_ledger": {"tools": {"pi": {day: {"in": 3, "cost_cny": 1.5}}}}}
        rows = self.build(tools, peers=[("mine", peer), ("other", peer), ("other", peer)])["rows"]
        self.assertEqual(len(rows), 3)
        by_tool = {r["tool"]: r for r in rows}
        for tool in ("codex", "gemini"):
            self.assertEqual([by_tool[tool][k] for k in ("tokens", "input", "read", "output", "thinking")],
                             [120, 10, 90, 8, 12])
        self.assertEqual(by_tool["codex"]["perf"]["tn"], 1)
        self.assertEqual(by_tool["pi"]["cny"], 1.5)
        self.assertNotIn("thinking", by_tool["pi"])

    def test_recent_events_only_and_privacy(self):
        now = int(datetime(2026, 12, 1, 12).timestamp())
        clock = patch.object(u.time, "time", return_value=now)
        clock.start()
        self.addCleanup(clock.stop)
        day = datetime.fromtimestamp(now).date().isoformat()
        def event(age, mid):
            return {"timestamp": datetime.fromtimestamp(now-age).astimezone().isoformat(),
                    "mid": mid, "model": "m", "in": 600000}
        usage = {"in": 1200000, "cost": 2}
        cache = {"claude": {"/private/name.jsonl": {"proj": "/private/project",
                 "days": {day: usage}, "events": [event(600, "a"), event(10, "b"), event(10, "b")]}}}
        result = self.build({"claude": {day: usage}}, cache)
        self.assertFalse(result["spikes"])
        self.assertEqual(result["sessions"][0]["project"], "project")
        self.assertNotIn("private", json.dumps(result))
        self.assertEqual(sum(r["tokens"] for r in result["rows"]), 1200000)
        cache["claude"]["/private/name.jsonl"]["events"].append(event(1, "c"))
        self.assertEqual(self.build({}, cache)["spikes"][0]["tokens"], 1200000)

    def test_codex_replay_and_partial_failure(self):
        now = int(u.time.time())
        dt = datetime.fromtimestamp(now).astimezone()
        day = dt.date().isoformat()
        event = [dt.isoformat(), day, None, None, None, None, 600000, 500000,
                 0, 0, 1, "m", "response"]
        entry = {"canonical": True, "event_count": 3, "drop_count": 1,
                 "days": {day: {"in": 600000, "cached": 500000}}}
        cache = {"codex": {"file": entry, "mirror": dict(entry, canonical=False)},
                 "pi": {"broken": None}}
        with patch.object(u, "_iter_codex_cached_events", return_value=[event, event]) as read:
            result = self.build({}, cache)
            read.assert_called_once_with("file", 1, 2)
        self.assertFalse(result["spikes"])
        self.assertEqual(len(result["sessions"]), 1)
        self.assertEqual(result["sessions"][0]["tokens"], 600000)
        self.assertNotIn("seconds", result["sessions"][0])
        self.assertTrue(any("pi" in warning for warning in result["warnings"]))

    def test_cost_disagreement_is_local_to_the_day_and_corrupt_data_is_skipped(self):
        tool = {
            "2026-12-10": {"in": 10, "cost": 3, "models": {"test": {"in": 10, "cost": 4}}},
            "2026-12-11": {"in": 20, "cost": 1},
            "2026-12-12": {"in": -1},
            "2026-12-13": {"in": 2**64},
        }
        data = self.build({"claude": tool})
        self.assertEqual(len(data["rows"]), 2)
        self.assertTrue(data["rows"][0]["costMismatch"])
        self.assertNotIn("costMismatch", data["rows"][1])
        self.assertEqual(data["rows"][0]["cost"], 4)
        self.assertTrue(data["warnings"])

    def test_cli_empty(self):
        with tempfile.TemporaryDirectory() as home:
            out = subprocess.check_output([sys.executable, str(SCRIPT), "--insights"],
                                          env=dict(os.environ, HOME=home, USERPROFILE=home), timeout=10)
            data = json.loads(out)
            self.assertEqual(data["rows"], [])
            self.assertTrue(data["warnings"])
