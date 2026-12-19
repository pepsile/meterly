"""T3 Code Antigravity quota via `agy usage --json`, and sharing it across synced devices."""
import json
import os
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

try:
    from .test_codex_limits import USAGE
except ImportError:
    from test_codex_limits import USAGE

NOW = 1_800_000_000

USAGE_OUTPUT = {
    "status": "SUCCESS",
    "command": {"name": "usage", "data": {"groups": [
        {"name": "Gemini Models", "buckets": [
            {"id": "gemini-weekly", "name": "Weekly Limit Remaining", "window": "weekly",
             "remaining_fraction": 0.86, "reset_time": "2027-01-15T10:00:08Z"},
            {"id": "gemini-5h", "name": "Five Hour Limit Remaining", "window": "5h",
             "remaining_fraction": 0.94, "reset_time": "2027-01-10T22:35:36Z"},
        ]},
        {"name": "Claude and GPT models", "buckets": [
            {"id": "3p-weekly", "name": "Weekly Limit Remaining", "window": "weekly",
             "remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z"},
            {"id": "3p-5h", "name": "Five Hour Limit Remaining", "window": "5h",
             "remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z"},
        ]},
    ]}},
}


class T3AntigravityQuotaTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.t3 = self.root / "t3"
        self.profile = self.t3 / "userdata" / "providers" / "antigravity" / "p1"
        self.token = self.profile / "antigravity-acp" / "antigravity-oauth-token"
        self.token.parent.mkdir(parents=True)
        self.token_text = json.dumps({"token": {"access_token": "secret"}, "id_token_email": "me@example.com"})
        self.token.write_text(self.token_text, encoding="utf-8")
        self.user_dir = self.root / "tokei"
        self.user_dir.mkdir()
        for name, value in [("_USER_DIR", str(self.user_dir)),
                            ("PROVIDER_QUOTA_CACHE", str(self.user_dir / "provider_quota_cache.json")),
                            ("_load_tokei_config", lambda: {"sync_dir": str(self.root / "sync"),
                                                            "device_id": "Mac"})]:
            patcher = mock.patch.object(USAGE, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        env = mock.patch.dict(os.environ, {"T3CODE_HOME": str(self.t3)})
        env.start()
        self.addCleanup(env.stop)

    def install_cli(self, script):
        exe = self.t3 / "tools" / "antigravity-acp" / "darwin-arm64" / "versions" / "abc" / "antigravity"
        exe.parent.mkdir(parents=True)
        exe.write_text(f"#!{sys.executable}\n{script}", encoding="utf-8")
        exe.chmod(exe.stat().st_mode | stat.S_IXUSR)
        return exe

    def peer(self, device, updated, used=40.0, account="me@example.com", reset=NOW + 86400):
        sync = self.root / "sync"
        sync.mkdir(exist_ok=True)
        reading = {"updated": updated, "account_key": USAGE._antigravity_account_key(account),
                   "windows": [{"id": "antigravity-gemini-weekly", "title": "Gemini 周",
                                "used_pct": used, "reset": reset, "window_minutes": 10080}]}
        (sync / f"{device}.json").write_text(json.dumps(
            {"_device": device, "_ts": updated, "_antigravity_quota": reading}), encoding="utf-8")

    def test_cli_output_maps_to_quota_windows_and_drops_placeholder_resets(self):
        quota = USAGE._normalize_antigravity_quota_summary(USAGE._antigravity_cli_usage_summary(USAGE_OUTPUT))
        windows = {row["id"]: row for row in quota["windows"]}
        self.assertAlmostEqual(windows["antigravity-gemini-weekly"]["used_pct"], 14.0)
        self.assertEqual(windows["antigravity-gemini-weekly"]["reset"],
                         USAGE._provider_epoch("2027-01-15T10:00:08Z"))
        self.assertEqual(windows["antigravity-3p-weekly"]["used_pct"], 0.0)
        self.assertIsNone(windows["antigravity-3p-weekly"]["reset"])
        self.assertIsNone(USAGE._antigravity_cli_usage_summary({"status": "ERROR"}))

    @unittest.skipIf(os.name == "nt", "uses a POSIX script as the CLI")
    def test_runs_cli_in_a_private_home_and_leaves_no_token_copy(self):
        seen = self.root / "seen.json"
        self.install_cli(
            "import json, os, sys\n"
            "token = os.path.join(os.environ['HOME'], '.gemini', 'antigravity-cli', 'antigravity-oauth-token')\n"
            f"json.dump({{'argv': sys.argv[1:], 'home': os.environ['HOME'], 'token': open(token).read(),\n"
            "           'update': os.environ.get('AGY_CLI_DISABLE_AUTO_UPDATE'),\n"
            "           'api_key': os.environ.get('GEMINI_API_KEY')}, open(%r, 'w'))\n"
            "open(token, 'w').write('refreshed')\n"
            "print(%s)\n" % (str(seen), json.dumps(json.dumps(USAGE_OUTPUT))))
        with mock.patch.dict(os.environ, {"GEMINI_API_KEY": "leak"}), \
                mock.patch.object(USAGE, "_fetch_antigravity_process_quota", return_value={}):
            quota = USAGE.fetch_antigravity_quota()
            cached = USAGE.fetch_antigravity_quota()
        run = json.loads(seen.read_text())
        self.assertEqual(run["argv"], ["usage", "--json"])
        self.assertEqual(run["token"], self.token_text)
        self.assertEqual(run["update"], "true")
        self.assertIsNone(run["api_key"])
        self.assertFalse(os.path.exists(run["home"]))
        self.assertEqual(self.token.read_text(encoding="utf-8"), self.token_text)
        self.assertEqual(quota["source"], "antigravity-t3")
        self.assertEqual(quota["account"], "me@example.com")
        self.assertEqual(cached, quota)
        self.assertNotIn("secret", Path(USAGE.PROVIDER_QUOTA_CACHE).read_text())

    def test_running_language_server_wins_over_t3(self):
        local = {"available": True, "windows": [], "stale": False}
        with mock.patch.object(USAGE, "_fetch_antigravity_process_quota", return_value=local), \
                mock.patch.object(USAGE, "fetch_t3_antigravity_quota") as t3:
            self.assertIs(USAGE.fetch_antigravity_quota(), local)
        t3.assert_not_called()

    def test_sync_payload_carries_windows_without_account_details(self):
        quota = USAGE._normalize_antigravity_quota_summary(USAGE._antigravity_cli_usage_summary(USAGE_OUTPUT))
        quota.update(account="me@example.com", plan="Pro")
        snapshot = USAGE._sync_safe_usage_payload({"antigravity": quota})
        self.assertNotIn("antigravity", snapshot)
        reading = snapshot["_antigravity_quota"]
        self.assertNotIn("me@example.com", json.dumps(snapshot))
        self.assertNotIn("Pro", json.dumps(snapshot))
        self.assertEqual(reading["account_key"], USAGE._antigravity_account_key("ME@example.com "))
        self.assertEqual(len(reading["windows"]), 4)
        # A reading borrowed from a peer is never republished as this device's own.
        self.assertNotIn("_antigravity_quota",
                         USAGE._sync_safe_usage_payload({"antigravity": dict(quota, source="peer")}))

    def test_peer_reading_must_be_fresh_and_from_the_same_account(self):
        self.peer("Mac mini", NOW - 120, used=40.0)
        self.peer("home", NOW - 60, used=50.0, account="other@example.com")
        self.peer("Windows", NOW - USAGE._ANTIGRAVITY_PEER_MAX_AGE - 1, used=60.0)
        self.peer("Mac", NOW - 10, used=70.0)  # this device's own snapshot
        key = USAGE._antigravity_account_key("me@example.com")
        quota = USAGE._peer_antigravity_quota(key, now=NOW)
        self.assertEqual((quota["device"], quota["windows"][0]["used_pct"]), ("Mac mini", 40.0))
        self.assertEqual(quota["source"], "peer")
        self.assertIsNone(USAGE._peer_antigravity_quota(None, now=NOW))
        with self.assertRaisesRegex(RuntimeError, "账号冲突"):
            USAGE._peer_antigravity_quota(None, now=NOW, report_conflict=True)

    def test_signed_out_accepts_only_one_identifiable_account(self):
        self.token.unlink()
        now = int(USAGE.time.time())
        self.peer("missing", now, account=None)
        self.assertIsNone(USAGE._peer_antigravity_quota(None, now=now))
        self.peer("laptop", now - 5)
        self.peer("desktop", now - 10)
        self.peer("invalid", now, used=None, account="invalid@example.com")
        with mock.patch.object(USAGE, "fetch_antigravity_quota", return_value={}):
            self.assertEqual(USAGE.scan_antigravity_quota()["device"], "laptop")
            self.peer("foreign", now, account="other@example.com")
            with self.assertRaisesRegex(RuntimeError, "账号冲突"):
                USAGE.scan_antigravity_quota()

    def test_only_matching_peer_supplies_anchors_and_events(self):
        key = USAGE._antigravity_account_key("me@example.com")
        window = "antigravity-gemini-weekly"
        snapshots = [(name, {"_ledger": {"tools": {"codex": {}}},
                             "_antigravity_quota": {"account_key": identity},
                             "_quota_anchors": {window: [name], "codex": [name]},
                             "_antigravity_quota_events": {"sample": []}})
                     for name, identity in [("mine", key), ("unknown", None), ("other", "a" * 16)]]
        with mock.patch.object(USAGE, "_sync_peer_snapshots", return_value=snapshots), \
             mock.patch.object(USAGE, "_load_ledger", return_value={}):
            devices, anchors = USAGE._quota_device_ledgers(key)
        self.assertEqual([a[window] for a in anchors if window in a], [["mine"]])
        self.assertEqual([a["codex"] for a in anchors], [["mine"], ["unknown"], ["other"]])
        self.assertEqual([n for n, _, snap, _ in devices if snap and "_antigravity_quota_events" in snap],
                         ["mine"])

    def test_anchor_switch_restores_only_the_selected_account(self):
        window = "antigravity-gemini-weekly"
        anchors = {window: ["legacy"], "codex": ["stable"]}
        USAGE._select_antigravity_anchors(anchors, "a" * 16)
        self.assertNotIn(window, anchors)
        anchors[window] = ["mine"]
        USAGE._select_antigravity_anchors(anchors, "b" * 16)
        self.assertNotIn(window, anchors)
        USAGE._select_antigravity_anchors(anchors, "a" * 16)
        self.assertEqual(anchors[window], ["mine"])
        self.assertEqual(anchors["codex"], ["stable"])

    def test_scan_falls_back_to_peer_and_does_not_record_its_anchors(self):
        now = int(USAGE.time.time())
        self.peer("Mac mini", now - 60, used=40.0, reset=now + 86400)
        with mock.patch.object(USAGE, "fetch_antigravity_quota", return_value={}):
            quota = USAGE.scan_antigravity_quota()
        self.assertEqual(quota["device"], "Mac mini")
        payload = {"antigravity": quota}
        self.assertEqual(USAGE._quota_antigravity_readings(payload, now), {})
        self.assertIn("antigravity-gemini-weekly",
                      USAGE._quota_antigravity_readings(payload, now, observed_only=False))


if __name__ == "__main__":
    unittest.main()
