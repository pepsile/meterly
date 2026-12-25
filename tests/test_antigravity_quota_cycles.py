"""Antigravity cycle attribution, retention and forecasts use synthetic data only."""
import json
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE


class AntigravityQuotaCycleTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.now = 1_800_000_000
        for name, file in [("_QUOTA_ANCHOR_FILE", "cycles.json"),
                           ("_ANTIGRAVITY_QUOTA_USAGE_FILE", "events.json")]:
            patcher = mock.patch.object(USAGE, name, str(Path(self.tmp.name) / file))
            patcher.start(); self.addCleanup(patcher.stop)

    def event(self, identity, amount=100, model="gemini-flash-worker-agy", offset=-60):
        return {"id": identity, "timestamp": datetime.fromtimestamp(self.now + offset, timezone.utc).isoformat(),
                "model": model, "tokens": {"input": amount, "output": 20, "cached": amount // 2, "thoughts": 5}}

    def cache(self, events, signature="one"):
        entry = {"sid": "ag-session", "rank": 3, "v": USAGE._GEMINI_PARSE_VERSION,
                 "sig": signature, "updated": "2027-01-15", "mtime": 1, "events": events}
        return {"gemini": {"/synthetic/conversations/session.db": entry}}

    def payload(self, argon=False):
        windows = [
            {"id": "antigravity-gemini-weekly", "used_pct": 10, "reset": self.now + 6 * 86400 + 23 * 3600},
            {"id": "antigravity-gemini-5h", "used_pct": 40, "reset": self.now + 4 * 3600},
            {"id": "antigravity-3p-weekly", "used_pct": 20, "reset": self.now + 6 * 86400 + 23 * 3600},
            {"id": "antigravity-3p-5h", "used_pct": 80, "reset": self.now + 4 * 3600},
        ]
        if argon:
            windows.append({"id": "antigravity-gemini-argon-weekly", "used_pct": 30,
                            "reset": self.now + 6 * 86400 + 23 * 3600})
        return {"antigravity": {"available": True, "stale": False, "windows": windows}}

    def cycles(self, payload, cache, peers=()):
        devices = [(USAGE._QUOTA_SELF_DEVICE, {}, None, {}),
                   *[(name, {}, snapshot, {}) for name, snapshot in peers]]
        with mock.patch.object(USAGE, "_quota_detail_inputs", return_value=(payload, cache)), \
             mock.patch.object(USAGE, "_quota_device_ledgers", return_value=(devices, [])), \
             mock.patch.object(USAGE, "datetime", wraps=datetime) as clock:
            clock.now.return_value = datetime.fromtimestamp(self.now, timezone.utc)
            result = USAGE.build_quota_detail()
        return {cycle["window_id"]: cycle for cycle in result["cycles"] if cycle["tool"] == "antigravity"}

    def test_gemini_cli_and_duplicate_db_copies_are_excluded(self):
        events = [self.event("ag"), self.event("claude", 200, "claude-sonnet-4-6")]
        cache = self.cache(events)
        entry = next(iter(cache["gemini"].values()))
        cache["gemini"]["/copied/session.db"] = dict(entry, mtime=2)
        cache["gemini"]["/gemini/chats/cli.jsonl"] = dict(entry, rank=2, sid="cli", events=[self.event("cli", 9_000_000)])
        cycles = self.cycles(self.payload(), cache)
        self.assertEqual(len(cycles), 2)
        for key in ("antigravity-gemini-weekly",):
            self.assertEqual(cycles[key]["tokens"], 125, "cached tokens are already part of input")
            self.assertEqual(cycles[key]["devices"], {USAGE._QUOTA_SELF_DEVICE: 125})
            self.assertTrue(cycles[key]["projection_available"])
        self.assertEqual(cycles["antigravity-3p-weekly"]["tokens"], 225)
        self.assertEqual(cycles["antigravity-gemini-weekly"]["used_pct"], 10)
        self.assertNotIn("antigravity-gemini-5h", cycles)
        self.assertNotIn("antigravity-3p-5h", cycles)
        self.assertTrue(all(cycle["window"] == "week" for cycle in cycles.values()))

    def test_explicit_argon_pool_is_not_double_counted_as_shared_gemini(self):
        cache = self.cache([self.event("worker"), self.event("argon", 200, "gemini-pro-orchestrator-g1-pro")])
        cycles = self.cycles(self.payload(argon=True), cache)
        self.assertEqual(cycles["antigravity-gemini-weekly"]["tokens"], 125)
        self.assertEqual(cycles["antigravity-gemini-argon-weekly"]["tokens"], 225)
        self.assertEqual(sum(cycles[key]["tokens"] for key in ("antigravity-gemini-weekly", "antigravity-gemini-argon-weekly")), 350)

    def test_deleted_logs_retain_usage_and_current_prices_are_reapplied(self):
        cache = self.cache([self.event("one")])
        first = self.cycles(self.payload(), cache)
        with mock.patch.object(USAGE, "_gemini_event_cost", return_value=.42):
            after = self.cycles(self.payload(), {})
        key = "antigravity-gemini-weekly"
        self.assertEqual(first[key]["tokens"], after[key]["tokens"])
        self.assertEqual(after[key]["cost"], .42)
        saved = json.loads(Path(USAGE._ANTIGRAVITY_QUOTA_USAGE_FILE).read_text())
        self.assertEqual(len(saved["events"]), 1)
        self.assertNotIn("/synthetic", json.dumps(saved), "retain metrics, not source paths or conversation text")

    def test_cycle_boundaries_and_now_are_exact(self):
        cache = self.cache([self.event("before", offset=-3601), self.event("start", offset=-3600),
                            self.event("now", offset=0), self.event("future", offset=1)])
        cycles = self.cycles(self.payload(), cache)
        self.assertEqual(cycles["antigravity-gemini-weekly"]["tokens"], 250)

    def test_stale_unknown_and_expired_readings_do_not_become_live_forecasts(self):
        cache = self.cache([self.event("one")])
        payload = self.payload()
        self.cycles(payload, cache)
        payload["antigravity"]["stale"] = True
        cycles = self.cycles(payload, cache)
        self.assertTrue(all(cycle["used_pct"] is None for cycle in cycles.values()))
        self.assertTrue(all(not cycle["projection_available"] for cycle in cycles.values()))
        self.assertEqual(cycles["antigravity-gemini-weekly"]["tokens"], 125)
        payload["antigravity"]["stale"] = False
        for window in payload["antigravity"]["windows"]:
            window["reset"] = self.now
        self.assertEqual(USAGE._quota_antigravity_readings(payload, self.now), {})
        payload = self.payload()
        for window in payload["antigravity"]["windows"]:
            window["usage_known"] = False
        self.assertEqual(USAGE._quota_antigravity_readings(payload, self.now), {})

    def test_unassigned_models_keep_approximate_forecasts_for_known_usage(self):
        cache = self.cache([self.event("known"), self.event("unknown", model="unassigned")])
        cycles = self.cycles(self.payload(), cache)
        self.assertEqual(cycles["antigravity-gemini-weekly"]["tokens"], 125)
        self.assertTrue(cycles["antigravity-gemini-weekly"]["projection_available"])
        self.assertTrue(cycles["antigravity-gemini-weekly"]["approx"])

    def test_zero_token_unknown_record_does_not_disable_other_pools(self):
        empty = self.event("zero", 0, "unknown")
        empty["tokens"].update(output=0, thoughts=0)
        cycles = self.cycles(self.payload(), self.cache([self.event("known"), empty]))
        self.assertEqual(cycles["antigravity-gemini-weekly"]["tokens"], 125)
        self.assertTrue(cycles["antigravity-gemini-weekly"]["projection_available"])
        self.assertFalse(cycles["antigravity-gemini-weekly"]["approx"])

    def test_small_positive_weekly_usage_is_ready_for_direct_projection(self):
        payload = self.payload()
        payload["antigravity"]["windows"][0]["used_pct"] = .5
        cycles = self.cycles(payload, self.cache([self.event("known")]))
        self.assertEqual(cycles["antigravity-gemini-weekly"]["used_pct"], .5)
        self.assertTrue(cycles["antigravity-gemini-weekly"]["projection_available"])

    def test_delayed_snapshot_cannot_replace_a_newer_event_but_can_backfill_missing_ids(self):
        latest = self.cache([self.event("same", 200)], "latest")["gemini"]
        next(iter(latest.values()))["mtime"] = 2
        USAGE._remember_antigravity_quota_usage(latest, self.now)
        older = self.cache([self.event("same", 100), self.event("backfill", 300)], "older")["gemini"]
        rows = USAGE._remember_antigravity_quota_usage(older, self.now)
        self.assertEqual(sorted(row[2] for row in rows.values()), [200, 300])

    def test_newer_source_corrections_can_reduce_an_event_without_double_counting(self):
        original = self.cache([self.event("same", 200)], "original")["gemini"]
        USAGE._remember_antigravity_quota_usage(original, self.now)
        corrected = self.cache([self.event("same", 100)], "corrected")["gemini"]
        next(iter(corrected.values()))["mtime"] = 2
        rows = USAGE._remember_antigravity_quota_usage(corrected, self.now)
        self.assertEqual(len(rows), 1)
        self.assertEqual(next(iter(rows.values()))[2], 100)

    def peer_snapshot(self, events):
        """Publish events the way another machine's collector does."""
        with mock.patch.object(USAGE, "_ANTIGRAVITY_QUOTA_USAGE_FILE", str(Path(self.tmp.name) / "peer.json")):
            USAGE._remember_antigravity_quota_usage(
                {"/peer/session.db": dict(next(iter(self.cache(events)["gemini"].values())), sid="peer-session")},
                self.now)
            with mock.patch.object(USAGE, "compute", return_value={}), \
                 mock.patch.object(USAGE, "_load_ledger", return_value={}), \
                 mock.patch.object(USAGE, "_load_quota_anchors", return_value={}), \
                 mock.patch.object(USAGE, "_pricing_metadata", return_value={}):
                return USAGE._collect_sync_snapshot()

    def test_synced_peer_events_count_toward_the_account_cycle_per_device(self):
        peer = self.peer_snapshot([self.event("remote", 300)])
        self.assertEqual(len(peer["_antigravity_quota_events"]), 1)
        self.assertNotIn("/peer", json.dumps(peer), "publish metrics, not source paths")
        cycles = self.cycles(self.payload(), self.cache([self.event("local")]), [("Windows", peer)])
        weekly = cycles["antigravity-gemini-weekly"]
        self.assertEqual(weekly["tokens"], 125 + 325)
        self.assertEqual(weekly["devices"], {USAGE._QUOTA_SELF_DEVICE: 125, "Windows": 325})

    def test_db_copied_between_devices_is_counted_once(self):
        events = [self.event("shared", 300)]
        peer = {"_antigravity_quota_events": USAGE._remember_antigravity_quota_usage(
            self.cache(events)["gemini"], self.now)}
        cycles = self.cycles(self.payload(), self.cache(events), [("Windows", peer)])
        self.assertEqual(cycles["antigravity-gemini-weekly"]["devices"], {USAGE._QUOTA_SELF_DEVICE: 325})

    def test_peer_without_published_events_leaves_an_empty_breakdown(self):
        cycles = self.cycles(self.payload(), {}, [("Windows", {})])
        self.assertEqual(cycles["antigravity-gemini-weekly"]["tokens"], 0)
        self.assertEqual(cycles["antigravity-gemini-weekly"]["devices"], {})

    def test_peer_antigravity_anchors_supply_current_and_past_cycles_without_local_write(self):
        # A device relying on peer Antigravity readings does not persist them
        # locally, so peer _quota_anchors must merge in memory to render both
        # the active cycle card and recent completed cycles.
        current_reset = self.now + 6 * 86400 + 23 * 3600
        previous_reset = self.now - 3600
        older_reset = previous_reset - 7 * 86400
        # Local anchor stopped at an older cycle, matching a machine that no
        # longer queries Antigravity directly.
        Path(USAGE._QUOTA_ANCHOR_FILE).write_text(json.dumps({
            "anchors": {
                "antigravity-gemini-weekly": [
                    {"reset": older_reset, "first_seen": older_reset - 86400,
                     "last_seen": older_reset - 60, "max_used": 33.0,
                     "window": "week", "confirmed_reset": True},
                ]
            }
        }), encoding="utf-8")
        peer_anchors = {
            "antigravity-gemini-weekly": [
                {"reset": older_reset, "first_seen": older_reset - 86400,
                 "last_seen": older_reset - 10, "max_used": 36.0,
                 "window": "week", "confirmed_reset": True},
                {"reset": previous_reset, "first_seen": older_reset + 60,
                 "last_seen": previous_reset - 10, "max_used": 98.5,
                 "window": "week", "confirmed_reset": True},
                {"reset": current_reset, "first_seen": previous_reset + 60,
                 "last_seen": self.now - 30, "max_used": 0.7,
                 "window": "week", "confirmed_reset": True},
            ],
            "antigravity-3p-weekly": [
                {"reset": current_reset, "first_seen": previous_reset + 60,
                 "last_seen": self.now - 30, "max_used": 20.0,
                 "window": "week", "confirmed_reset": True},
            ],
            "unknown-provider-weekly": [
                {"reset": current_reset, "max_used": 50.0, "window": "week"},
            ],
        }
        peer = self.peer_snapshot([self.event("remote-current", 300),
                                   self.event("remote-prev", 500, offset=-7200)])
        peer_payload = self.payload()
        peer_payload["antigravity"]["source"] = "peer"
        devices = [(USAGE._QUOTA_SELF_DEVICE, {}, None, {}), ("Mac mini", {}, peer, {})]
        with mock.patch.object(USAGE, "_quota_detail_inputs", return_value=(peer_payload, {})), \
             mock.patch.object(USAGE, "_quota_device_ledgers", return_value=(devices, [peer_anchors])), \
             mock.patch.object(USAGE, "datetime", wraps=datetime) as clock:
            clock.now.return_value = datetime.fromtimestamp(self.now, timezone.utc)
            result = USAGE.build_quota_detail()

        gemini_cycles = [c for c in result["cycles"]
                         if c["tool"] == "antigravity" and c["window_id"] == "antigravity-gemini-weekly"]
        self.assertEqual(len(gemini_cycles), 3)
        current, previous, older = gemini_cycles
        self.assertTrue(current["current"])
        self.assertEqual(current["used_pct"], 10.0)
        self.assertTrue(current["projection_available"])
        self.assertEqual(current["tokens"], 325)
        self.assertEqual(current["devices"], {"Mac mini": 325})
        self.assertFalse(previous["current"])
        self.assertEqual(previous["used_pct"], 98.5)
        self.assertEqual(previous["tokens"], 525)
        self.assertEqual(older["used_pct"], 36.0)
        third_party = [c for c in result["cycles"]
                       if c["tool"] == "antigravity" and c["window_id"] == "antigravity-3p-weekly"]
        self.assertEqual(len(third_party), 1)
        self.assertTrue(third_party[0]["current"])

        # Peer anchors are merged for rendering only, never persisted back as local observations.
        saved = json.loads(Path(USAGE._QUOTA_ANCHOR_FILE).read_text(encoding="utf-8"))
        self.assertEqual([row["reset"] for row in saved["anchors"]["antigravity-gemini-weekly"]],
                         [older_reset])
        self.assertNotIn("unknown-provider-weekly", saved["anchors"])

    def test_mid_window_refill_splits_antigravity_cycle_and_projects_only_post_refill_usage(self):
        # Reproduces a weekly refill (78% -> 100%) whose reset timestamp does not move:
        # pre-refill tokens must move to a completed plan_change cycle so post-refill
        # projections never divide pre-refill tokens by post-refill used_pct.
        reset = self.now + 9 * 3600
        start = reset - 7 * 86400
        refill = self.now - 2 * 3600
        account_key = USAGE._antigravity_account_key("user@example.com")
        Path(USAGE._QUOTA_ANCHOR_FILE).write_text(json.dumps({
            "anchors": {
                "_antigravity_key": account_key,
                "antigravity-gemini-weekly": [{
                    "reset": reset, "first_seen": start + 60, "last_seen": refill - 60,
                    "max_used": 23.75, "window": "week", "confirmed_reset": True,
                }],
            }
        }), encoding="utf-8")
        history_path = Path(self.tmp.name) / "quota_history.json"
        history_path.write_text(json.dumps({
            "version": 1,
            "points": [
                {"timestamp": refill - 3600, "antigravityAccountKey": account_key,
                 "antigravityRemaining": {"antigravity-gemini-weekly": 76.25}},
                {"timestamp": refill - 60, "antigravityAccountKey": account_key,
                 "antigravityRemaining": {"antigravity-gemini-weekly": 78.0}},
                {"timestamp": refill, "antigravityAccountKey": account_key,
                 "antigravityRemaining": {"antigravity-gemini-weekly": 100.0}},
                {"timestamp": refill + 60, "antigravityAccountKey": account_key,
                 "antigravityRemaining": {"antigravity-gemini-weekly": 100.0}},
                {"timestamp": self.now - 60, "antigravityAccountKey": account_key,
                 "antigravityRemaining": {"antigravity-gemini-weekly": 98.27}},
            ],
        }), encoding="utf-8")
        payload = {
            "antigravity": {
                "available": True, "stale": False,
                "account": "user@example.com", "updated": self.now,
                "windows": [{
                    "id": "antigravity-gemini-weekly", "used_pct": 1.73,
                    "reset": reset, "usage_known": True,
                }],
            }
        }
        cache = self.cache([
            self.event("before-refill", 10_000, offset=-3 * 3600),
            self.event("after-refill", 200, offset=-1800),
        ])
        devices = [(USAGE._QUOTA_SELF_DEVICE, {}, None, {})]
        with mock.patch.object(USAGE, "_QUOTA_HISTORY_FILE", str(history_path)), \
             mock.patch.object(USAGE, "_quota_detail_inputs", return_value=(payload, cache)), \
             mock.patch.object(USAGE, "_quota_device_ledgers", return_value=(devices, [])), \
             mock.patch.object(USAGE, "datetime", wraps=datetime) as clock:
            clock.now.return_value = datetime.fromtimestamp(self.now, timezone.utc)
            result = USAGE.build_quota_detail()

        gemini = [c for c in result["cycles"]
                  if c["tool"] == "antigravity" and c["window_id"] == "antigravity-gemini-weekly"]
        self.assertEqual(len(gemini), 2)
        current, previous = gemini
        self.assertTrue(current["current"])
        self.assertFalse(current["plan_change"])
        self.assertEqual((current["start"], current["end"]), (refill, reset))
        self.assertEqual(current["tokens"], 225)
        self.assertEqual(current["used_pct"], 1.73)
        self.assertTrue(current["projection_available"])
        self.assertFalse(previous["current"])
        self.assertTrue(previous["plan_change"])
        self.assertEqual((previous["start"], previous["end"]), (start, refill))
        self.assertEqual(previous["tokens"], 10_025)
        self.assertAlmostEqual(previous["used_pct"], 23.75)

        # Fresh post-refill observations raise the new segment; cached pre-refill ones do not.
        payload["antigravity"]["updated"] = refill - 30
        payload["antigravity"]["windows"][0]["used_pct"] = 22.0
        USAGE._record_local_quota_readings(payload, self.now + 30)
        saved = USAGE._load_quota_anchors()["antigravity-gemini-weekly"]
        after_row = next(row for row in saved if row["reset"] == reset)
        self.assertAlmostEqual(after_row["max_used"], 1.73)

        payload["antigravity"]["updated"] = self.now + 60
        payload["antigravity"]["windows"][0]["used_pct"] = 3.5
        USAGE._record_local_quota_readings(payload, self.now + 60)
        saved = USAGE._load_quota_anchors()["antigravity-gemini-weekly"]
        after_row = next(row for row in saved if row["reset"] == reset)
        self.assertAlmostEqual(after_row["max_used"], 3.5)

    def test_small_antigravity_rebound_and_other_account_history_do_not_split(self):
        reset = self.now + 9 * 3600
        start = reset - 7 * 86400
        account_key = USAGE._antigravity_account_key("user@example.com")
        other_key = USAGE._antigravity_account_key("other@example.com")
        anchors = {
            "_antigravity_key": account_key,
            "antigravity-gemini-weekly": [{
                "reset": reset, "first_seen": start + 60, "last_seen": self.now,
                "max_used": 23.76, "window": "week", "confirmed_reset": True,
            }],
        }
        points = [
            {"timestamp": self.now - 7200, "antigravityAccountKey": account_key,
             "antigravityRemaining": {"antigravity-gemini-weekly": 76.24}},
            {"timestamp": self.now - 3600, "antigravityAccountKey": account_key,
             "antigravityRemaining": {"antigravity-gemini-weekly": 78.0}},
            {"timestamp": self.now - 1800, "antigravityAccountKey": account_key,
             "antigravityRemaining": {"antigravity-gemini-weekly": 78.1}},
            # Another account's 100% readings must never split this account's cycle.
            {"timestamp": self.now - 1200, "antigravityAccountKey": other_key,
             "antigravityRemaining": {"antigravity-gemini-weekly": 100.0}},
            {"timestamp": self.now - 600, "antigravityAccountKey": other_key,
             "antigravityRemaining": {"antigravity-gemini-weekly": 100.0}},
            # A single-sample glitch must not split either.
            {"timestamp": self.now - 300, "antigravityAccountKey": account_key,
             "antigravityRemaining": {"antigravity-gemini-weekly": 100.0}},
            {"timestamp": self.now - 240, "antigravityAccountKey": account_key,
             "antigravityRemaining": {"antigravity-gemini-weekly": 78.0}},
        ]
        self.assertFalse(USAGE._split_quota_plan_changes(anchors, self.now, points))
        self.assertEqual(len(anchors["antigravity-gemini-weekly"]), 1)

    def test_unsplit_mid_window_refill_disables_projection_instead_of_exploding(self):
        # Without quota_history.json (e.g. a headless collector before peer sync),
        # a large drop below the cycle peak must not divide prior usage by the new used_pct.
        reset = self.now + 9 * 3600
        start = reset - 7 * 86400
        account_key = USAGE._antigravity_account_key("user@example.com")
        Path(USAGE._QUOTA_ANCHOR_FILE).write_text(json.dumps({
            "anchors": {
                "_antigravity_key": account_key,
                "antigravity-gemini-weekly": [{
                    "reset": reset, "first_seen": start + 60, "last_seen": self.now - 60,
                    "max_used": 23.76, "window": "week", "confirmed_reset": True,
                }],
            }
        }), encoding="utf-8")
        payload = {
            "antigravity": {
                "available": True, "stale": False,
                "account": "user@example.com", "updated": self.now,
                "windows": [{
                    "id": "antigravity-gemini-weekly", "used_pct": 1.73,
                    "reset": reset, "usage_known": True,
                }],
            }
        }
        empty_history = str(Path(self.tmp.name) / "missing_history.json")
        with mock.patch.object(USAGE, "_QUOTA_HISTORY_FILE", empty_history):
            cycles = self.cycles(payload, self.cache([self.event("before", 10_000, offset=-3600)]))
        weekly = cycles["antigravity-gemini-weekly"]
        self.assertEqual(weekly["tokens"], 10_025)
        self.assertEqual(weekly["used_pct"], 1.73)
        self.assertFalse(weekly["projection_available"])

    def test_peer_split_anchor_upgrades_unsplit_local_view_regardless_of_peer_order(self):
        reset = self.now + 9 * 3600
        start = reset - 7 * 86400
        refill = self.now - 2 * 3600
        account_key = USAGE._antigravity_account_key("user@example.com")
        unsplit_anchor = {
            "reset": reset, "first_seen": start + 60, "last_seen": self.now - 60,
            "max_used": 23.76, "window": "week", "confirmed_reset": True,
        }
        split_peer_anchors = {
            "antigravity-gemini-weekly": [
                {"reset": refill, "start": start, "first_seen": start + 60,
                 "last_seen": refill, "max_used": 23.76, "window": "week",
                 "confirmed_reset": True, "plan_change": True},
                {"reset": reset, "start": refill, "first_seen": refill,
                 "last_seen": self.now - 30, "max_used": 1.73, "window": "week",
                 "confirmed_reset": True},
            ]
        }
        unsplit_peer_anchors = {"antigravity-gemini-weekly": [dict(unsplit_anchor, max_used=24.5)]}
        for order in ([split_peer_anchors, unsplit_peer_anchors],
                      [unsplit_peer_anchors, split_peer_anchors]):
            with self.subTest(first_split=order[0] is split_peer_anchors):
                Path(USAGE._QUOTA_ANCHOR_FILE).write_text(json.dumps({
                    "anchors": {"_antigravity_key": account_key,
                                "antigravity-gemini-weekly": [dict(unsplit_anchor)]}
                }), encoding="utf-8")
                payload = {
                    "antigravity": {
                        "available": True, "stale": False,
                        "account": "user@example.com", "updated": self.now,
                        "windows": [{
                            "id": "antigravity-gemini-weekly", "used_pct": 1.73,
                            "reset": reset, "usage_known": True,
                        }],
                    }
                }
                cache = self.cache([
                    self.event("before-refill", 10_000, offset=-3 * 3600),
                    self.event("after-refill", 200, offset=-1800),
                ])
                devices = [(USAGE._QUOTA_SELF_DEVICE, {}, None, {})]
                empty_history = str(Path(self.tmp.name) / "missing_history.json")
                with mock.patch.object(USAGE, "_QUOTA_HISTORY_FILE", empty_history), \
                     mock.patch.object(USAGE, "_quota_detail_inputs", return_value=(payload, cache)), \
                     mock.patch.object(USAGE, "_quota_device_ledgers", return_value=(devices, order)), \
                     mock.patch.object(USAGE, "datetime", wraps=datetime) as clock:
                    clock.now.return_value = datetime.fromtimestamp(self.now, timezone.utc)
                    result = USAGE.build_quota_detail()
                gemini = [c for c in result["cycles"]
                          if c["tool"] == "antigravity" and c["window_id"] == "antigravity-gemini-weekly"]
                self.assertEqual(len(gemini), 2)
                current, previous = gemini
                self.assertEqual((current["start"], current["end"], current["tokens"]), (refill, reset, 225))
                self.assertTrue(current["projection_available"])
                self.assertEqual((previous["start"], previous["end"], previous["tokens"]), (start, refill, 10_025))
                self.assertTrue(previous["plan_change"])
                # Local disk remains unmodified by peer merge.
                saved = json.loads(Path(USAGE._QUOTA_ANCHOR_FILE).read_text())["anchors"]["antigravity-gemini-weekly"]
                self.assertEqual(len(saved), 1)
                self.assertNotIn("start", saved[0])


if __name__ == "__main__":
    unittest.main()
