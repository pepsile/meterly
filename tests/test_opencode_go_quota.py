"""Tests for OpenCode paths, OpenCode Go quota, and custom Claude/Codex home env vars."""
import importlib.util
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

try:
    from .test_codex_limits import USAGE
except ImportError:
    from test_codex_limits import USAGE

REPO_ROOT = Path(__file__).resolve().parents[1]
USAGE_SCRIPT = REPO_ROOT / "usage.30s.py"

SAMPLE_GO_USAGE = {
    "usage": {
        "rolling": {
            "status": "ok",
            "percent": 37,
            "resetsAt": "2027-01-10T14:12:03.000Z",
        },
        "weekly": {
            "status": "ok",
            "percent": 62.5,
            "resetsAt": "2027-01-15T00:00:00.000Z",
        },
        "monthly": {
            "status": "ok",
            "percent": 0,
            "resetsAt": "2027-02-01T00:00:00.000Z",
        },
    },
}


def _load_usage_module(env_overrides):
    spec = importlib.util.spec_from_file_location("usage_env_probe", USAGE_SCRIPT)
    module = importlib.util.module_from_spec(spec)
    with mock.patch.dict(os.environ, env_overrides, clear=False):
        spec.loader.exec_module(module)
    return module


class CustomHomeEnvVarTests(unittest.TestCase):
    def test_claude_config_dir_and_codex_home_override_defaults(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            claude_cfg = root / "custom-claude"
            codex_home = root / "custom-codex"
            custom_db = root / "alt" / "my-opencode.db"
            mod = _load_usage_module({
                "CLAUDE_CONFIG_DIR": str(claude_cfg),
                "CODEX_HOME": str(codex_home),
                "OPENCODE_DB": str(custom_db),
            })

            self.assertEqual(mod.CLAUDE_CONFIG_DIR, os.path.abspath(claude_cfg))
            self.assertEqual(mod.CLAUDE_DIR, os.path.abspath(claude_cfg / "projects"))
            self.assertEqual(mod.CODEX_HOME, os.path.abspath(codex_home))
            self.assertEqual(mod.CODEX_DIR, os.path.abspath(codex_home / "sessions"))
            self.assertEqual(mod.CODEX_ARCHIVED_DIR, os.path.abspath(codex_home / "archived_sessions"))
            self.assertEqual(mod.CODEX_AUTH, os.path.abspath(codex_home / "auth.json"))
            self.assertEqual(mod.CODEX_CONFIG, os.path.abspath(codex_home / "config.toml"))
            self.assertEqual(mod.OPENCODE_DB, os.path.abspath(custom_db))

    def test_blank_custom_home_env_vars_fall_back_to_defaults(self):
        mod = _load_usage_module({
            "CLAUDE_CONFIG_DIR": "   ",
            "CODEX_HOME": "",
            "OPENCODE_DB": "",
        })
        self.assertEqual(mod.CLAUDE_DIR, os.path.join(mod.HOME, ".claude", "projects"))
        self.assertEqual(mod.CODEX_DIR, os.path.join(mod.HOME, ".codex", "sessions"))
        self.assertEqual(mod.CODEX_ARCHIVED_DIR, os.path.join(mod.HOME, ".codex", "archived_sessions"))
        self.assertEqual(mod.CODEX_AUTH, os.path.join(mod.HOME, ".codex", "auth.json"))
        self.assertEqual(mod.CODEX_CONFIG, os.path.join(mod.HOME, ".codex", "config.toml"))
        self.assertIn(
            os.path.abspath(os.path.join(mod.HOME, "Library", "Application Support", "opencode")),
            mod.OPENCODE_DATA_DIRS,
        )


class OpenCodePathDiscoveryTests(unittest.TestCase):
    def test_opencode_db_env_var_points_directly_to_db_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            default_dir = root / "default-opencode"
            default_dir.mkdir()
            (default_dir / "opencode.db").write_bytes(b"default")
            custom_db = root / "elsewhere" / "custom.db"
            custom_db.parent.mkdir()
            custom_db.write_bytes(b"custom")

            with mock.patch.dict(os.environ, {"OPENCODE_DB": str(custom_db)}), \
                 mock.patch.object(USAGE, "OPENCODE_DATA_DIR", str(default_dir)), \
                 mock.patch.object(USAGE, "OPENCODE_DATA_DIRS", [str(default_dir)]), \
                 mock.patch.object(USAGE, "OPENCODE_DB", str(default_dir / "opencode.db")):
                self.assertEqual(USAGE._opencode_db_paths(), [str(custom_db.resolve())])

            with mock.patch.dict(os.environ, {"OPENCODE_DB": str(root / "missing.db")}), \
                 mock.patch.object(USAGE, "OPENCODE_DATA_DIR", str(default_dir)), \
                 mock.patch.object(USAGE, "OPENCODE_DATA_DIRS", [str(default_dir)]):
                self.assertEqual(USAGE._opencode_db_paths(), [])

    def test_macos_application_support_dir_is_discovered_for_db_and_json(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app_support = root / "Library" / "Application Support" / "opencode"
            messages = app_support / "storage" / "message"
            messages.mkdir(parents=True)
            db_path = app_support / "opencode.db"
            db_path.write_bytes(b"sqlite")

            with mock.patch.dict(os.environ, {
                "OPENCODE_DB": "",
                "OPENCODE_DATA_DIR": "",
                "TOKEI_OPENCODE_DATA_DIR": "",
                "TOKEI_OPENCODE_DIR": "",
            }), \
                 mock.patch.object(USAGE, "OPENCODE_DATA_DIR", str(root / "missing-share")), \
                 mock.patch.object(USAGE, "OPENCODE_DATA_DIRS", [str(app_support)]), \
                 mock.patch.object(USAGE, "OPENCODE_DB", str(root / "missing.db")), \
                 mock.patch.object(USAGE, "OPENCODE_DIR", str(root / "missing-msg")):
                self.assertEqual(USAGE._opencode_db_paths(), [str(db_path.resolve())])
                self.assertEqual(USAGE._opencode_json_dirs(), [str(messages.resolve())])


class OpenCodeGoQuotaTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.user_dir = self.root / "tokei"
        self.user_dir.mkdir()
        self.data_dir = self.root / "opencode-data"
        self.data_dir.mkdir()
        self.config_dir = self.root / "opencode-config"
        self.config_dir.mkdir()

        for attr, value in [
            ("_USER_DIR", str(self.user_dir)),
            ("_TOKEI_CONFIG", str(self.user_dir / "config.json")),
            ("PROVIDER_QUOTA_CACHE", str(self.user_dir / "provider_quota_cache.json")),
            ("OPENCODE_DATA_DIR", str(self.data_dir)),
            ("OPENCODE_DATA_DIRS", [str(self.data_dir)]),
            ("HOME", str(self.root)),
        ]:
            patcher = mock.patch.object(USAGE, attr, value)
            patcher.start()
            self.addCleanup(patcher.stop)

        env_patch = mock.patch.dict(os.environ, {
            "OPENCODE_GO_API_KEY": "",
            "OPENCODE_API_KEY": "",
            "OPENCODE_DATA_DIR": "",
            "OPENCODE_CONFIG_DIR": str(self.config_dir),
            "TOKEI_OPENCODE_DATA_DIR": "",
            "TOKEI_OPENCODE_CONFIG_DIR": "",
            "TOKEI_OPENCODE_GO_QUOTA": "",
        })
        env_patch.start()
        self.addCleanup(env_patch.stop)

    def test_normalize_parses_rolling_weekly_and_monthly_into_provider_quota_shape(self):
        quota = USAGE._normalize_opencode_go_quota(SAMPLE_GO_USAGE, updated=1_800_000_000)
        self.assertTrue(quota["available"])
        self.assertEqual(quota["plan"], "Go")
        self.assertIsNone(quota["account"])
        self.assertEqual(quota["details"], [])
        self.assertEqual(quota["source"], "opencode-go")
        self.assertEqual(quota["updated"], 1_800_000_000)
        self.assertFalse(quota["stale"])

        windows = quota["windows"]
        self.assertEqual(
            [(w["id"], w["title"], w["used_pct"], w["window_minutes"], w["usage_known"])
             for w in windows],
            [
                ("opencode-go-5h", "5h", 37.0, 300, True),
                ("opencode-go-weekly", "周", 62.5, 10080, True),
                ("opencode-go-monthly", "月", 0.0, 43200, True),
            ],
        )
        self.assertEqual(windows[0]["reset"], USAGE._provider_epoch("2027-01-10T14:12:03.000Z"))
        self.assertEqual(windows[1]["reset"], USAGE._provider_epoch("2027-01-15T00:00:00.000Z"))
        self.assertEqual(windows[2]["reset"], USAGE._provider_epoch("2027-02-01T00:00:00.000Z"))
        self.assertEqual(USAGE._normalize_opencode_go_quota({}), {})

    def test_credential_discovery_sources_and_precedence(self):
        self.assertIsNone(USAGE._opencode_go_api_key())

        # auth.json with opencode fallback
        auth_file = self.data_dir / "auth.json"
        auth_file.write_text(json.dumps({
            "opencode": {"type": "api", "key": "oc_sk_fallback"},
        }), encoding="utf-8")
        self.assertEqual(USAGE._opencode_go_api_key(), "oc_sk_fallback")

        # OPENCODE_API_KEY takes precedence over auth.json["opencode"]
        with mock.patch.dict(os.environ, {"OPENCODE_API_KEY": "oc_sk_env_generic"}):
            self.assertEqual(USAGE._opencode_go_api_key(), "oc_sk_env_generic")

        # opencode.json provider.opencode-go.options.apiKey with {env:...}
        cfg_file = self.config_dir / "opencode.json"
        cfg_file.write_text(json.dumps({
            "provider": {"opencode-go": {"options": {"apiKey": "{env:MY_GO_KEY}"}}},
        }), encoding="utf-8")
        with mock.patch.dict(os.environ, {"MY_GO_KEY": "oc_sk_cfg_env"}):
            self.assertEqual(USAGE._opencode_go_api_key(), "oc_sk_cfg_env")

        # auth.json["opencode-go"] takes precedence over opencode.json
        auth_file.write_text(json.dumps({
            "opencode": {"type": "api", "key": "oc_sk_fallback"},
            "opencode-go": {"type": "api-key", "key": "oc_sk_auth_go"},
        }), encoding="utf-8")
        self.assertEqual(USAGE._opencode_go_api_key(), "oc_sk_auth_go")

        # OPENCODE_GO_API_KEY env var has highest priority
        with mock.patch.dict(os.environ, {"OPENCODE_GO_API_KEY": "oc_sk_env_go"}):
            self.assertEqual(USAGE._opencode_go_api_key(), "oc_sk_env_go")

    def test_skips_network_without_credentials_or_when_disabled(self):
        with mock.patch.object(USAGE, "_fetch_opencode_go_usage_json") as fetch:
            self.assertEqual(USAGE.scan_opencode_go_quota(), {})
        fetch.assert_not_called()

        with mock.patch.dict(os.environ, {
            "OPENCODE_GO_API_KEY": "oc_sk_secret",
            "TOKEI_OPENCODE_GO_QUOTA": "0",
        }), mock.patch.object(USAGE, "_fetch_opencode_go_usage_json") as fetch:
            self.assertEqual(USAGE.scan_opencode_go_quota(), {})
        fetch.assert_not_called()

        (self.user_dir / "config.json").write_text(
            json.dumps({"opencode_go_quota_enabled": False}), encoding="utf-8")
        with mock.patch.dict(os.environ, {"OPENCODE_GO_API_KEY": "oc_sk_secret"}), \
             mock.patch.object(USAGE, "_fetch_opencode_go_usage_json") as fetch:
            self.assertEqual(USAGE.scan_opencode_go_quota(), {})
        fetch.assert_not_called()

    def test_curl_passes_token_via_stdin_never_argv_and_falls_back_to_urllib(self):
        secret = "oc_sk_never_in_argv_12345"
        fake_proc = subprocess.CompletedProcess(
            args=["curl"], returncode=0,
            stdout=(json.dumps(SAMPLE_GO_USAGE) + "\n200").encode("utf-8"),
            stderr=b"",
        )
        with mock.patch("shutil.which", return_value="/usr/bin/curl"), \
             mock.patch("subprocess.run", return_value=fake_proc) as run_mock:
            data = USAGE._fetch_opencode_go_usage_json(secret)
        self.assertEqual(data, SAMPLE_GO_USAGE)
        argv = run_mock.call_args.args[0]
        self.assertNotIn(secret, " ".join(argv))
        self.assertIn("--config", argv)
        stdin_text = run_mock.call_args.kwargs["input"].decode("utf-8")
        self.assertIn(f"Bearer {secret}", stdin_text)
        self.assertIn(USAGE._OPENCODE_GO_USAGE_URL, stdin_text)

        # HTTP error does not leak token
        fail_proc = subprocess.CompletedProcess(
            args=["curl"], returncode=0, stdout=b"Forbidden\n403", stderr=b"")
        with mock.patch("shutil.which", return_value="/usr/bin/curl"), \
             mock.patch("subprocess.run", return_value=fail_proc):
            with self.assertRaises(RuntimeError) as ctx:
                USAGE._fetch_opencode_go_usage_json(secret)
        self.assertNotIn(secret, str(ctx.exception))
        self.assertIn("403", str(ctx.exception))

        # Without curl binary, falls back to _provider_json_request
        with mock.patch("shutil.which", return_value=None), \
             mock.patch.object(USAGE, "_provider_json_request", return_value=SAMPLE_GO_USAGE) as req:
            data = USAGE._fetch_opencode_go_usage_json(secret)
        self.assertEqual(data, SAMPLE_GO_USAGE)
        self.assertEqual(req.call_args.args[0], USAGE._OPENCODE_GO_USAGE_URL)
        self.assertEqual(req.call_args.kwargs["headers"]["Authorization"], f"Bearer {secret}")

    def test_cache_ttl_failure_backoff_and_secret_redaction(self):
        secret = "oc_sk_super_secret_token"
        with mock.patch.dict(os.environ, {"OPENCODE_GO_API_KEY": secret}):
            with mock.patch.object(
                USAGE, "_fetch_opencode_go_usage_json", return_value=SAMPLE_GO_USAGE
            ) as fetch:
                first = USAGE.scan_opencode_go_quota()
                second = USAGE.scan_opencode_go_quota()
            self.assertEqual(fetch.call_count, 1)
            self.assertEqual(first, second)
            self.assertTrue(first["available"])

            # Token must never be written to the cache file.
            cache_text = Path(USAGE.PROVIDER_QUOTA_CACHE).read_text(encoding="utf-8")
            self.assertNotIn(secret, cache_text)

            # Expire cache past TTL, simulate failure -> returns stale cached data and backs off.
            raw_cache = json.loads(cache_text)
            raw_cache["providers"]["opencode-go"]["fetched_at"] -= 600
            Path(USAGE.PROVIDER_QUOTA_CACHE).write_text(json.dumps(raw_cache), encoding="utf-8")

            with mock.patch.object(
                USAGE, "_fetch_opencode_go_usage_json", side_effect=RuntimeError("HTTP 503")
            ) as fetch_fail:
                stale = USAGE.scan_opencode_go_quota()
                backed_off = USAGE.scan_opencode_go_quota()
            self.assertEqual(fetch_fail.call_count, 1)
            self.assertTrue(stale["available"])
            self.assertTrue(stale["stale"])
            self.assertEqual(stale["source"], "cache")
            self.assertEqual(backed_off, stale)

    def test_compute_attaches_quota_only_when_available_and_sync_strips_it(self):
        quota = USAGE._normalize_opencode_go_quota(SAMPLE_GO_USAGE, updated=1_800_000_000)
        empty_ranges = USAGE._empty_token_ranges()
        empty_claude = {"ranges": {k: {"in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0.0,
                                       "models": {}, "sessions": set()} for k in USAGE.RANGE_KEYS},
                        "cur": {"in": 0, "out": 0, "cr": 0, "cw": 0, "name": "-"}}
        empty_codex = {"ranges": {k: {"in": 0, "out": 0, "cached": 0, "reason": 0, "cost": 0.0,
                                      "models": {}, "sessions": set()} for k in USAGE.RANGE_KEYS},
                       "reserve_ranges": {}, "reserve_quota": None,
                       "limits": {}, "limits_consumed": None, "limits_updated": None, "plan": None}
        empty_gemini = {"ranges": {k: {"in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0.0,
                                       "models": {}, "sessions": set()} for k in USAGE.RANGE_KEYS},
                        "days": {}}

        with mock.patch.object(USAGE, "_load_scan_cache", return_value={"v": USAGE._SCAN_CACHE_VERSION}), \
             mock.patch.object(USAGE, "_save_scan_cache"), \
             mock.patch.object(USAGE, "ledger_flush"), \
             mock.patch.object(USAGE, "_record_local_quota_readings"), \
             mock.patch.object(USAGE, "scan_claude", return_value=empty_claude), \
             mock.patch.object(USAGE, "scan_codex", return_value=empty_codex), \
             mock.patch.object(USAGE, "scan_gemini", return_value=empty_gemini), \
             mock.patch.object(USAGE, "scan_zcode", return_value={"ranges": empty_ranges}), \
             mock.patch.object(USAGE, "scan_pi", return_value={"ranges": empty_ranges}), \
             mock.patch.object(USAGE, "scan_deepseek_harness", return_value={"ranges": empty_ranges}), \
             mock.patch.object(USAGE, "scan_opencode", return_value={"ranges": empty_ranges}), \
             mock.patch.object(USAGE, "scan_claude_plan", return_value={}), \
             mock.patch.object(USAGE, "scan_antigravity_quota", return_value={}), \
             mock.patch.object(USAGE, "fetch_codex_reset_cards", return_value={}):

            with mock.patch.object(USAGE, "scan_opencode_go_quota", return_value=quota):
                result = USAGE.compute(local_only=False)
                local_result = USAGE.compute(local_only=True)
            self.assertEqual(result["opencode"]["quota"], quota)
            self.assertNotIn("quota", local_result["opencode"])

            synced = USAGE._sync_safe_usage_payload(result)
            self.assertNotIn("quota", synced["opencode"])

            with mock.patch.object(USAGE, "scan_opencode_go_quota", return_value={}):
                without_quota = USAGE.compute(local_only=False)
            self.assertNotIn("quota", without_quota["opencode"])

    def _write_peer_snapshot(self, sync_dir, device, updated, *, api_key="oc_sk_account_a", used=41.0):
        key = USAGE._opencode_go_account_key(api_key) if api_key else None
        payload = json.loads(json.dumps(SAMPLE_GO_USAGE))
        payload["usage"]["rolling"]["percent"] = used
        quota = USAGE._normalize_opencode_go_quota(payload, updated=updated, account_key=key)
        reading = USAGE._sync_opencode_go_quota(quota)
        (sync_dir / f"{device}.json").write_text(
            json.dumps({"_device": device, "_ts": updated, "_opencode_go_quota": reading}),
            encoding="utf-8",
        )

    def test_sync_payload_carries_hashed_opencode_go_quota_without_secrets(self):
        secret = "oc_sk_private_sync_key"
        account_key = USAGE._opencode_go_account_key(secret)
        self.assertRegex(account_key, r"^[0-9a-f]{16}$")
        quota = USAGE._normalize_opencode_go_quota(
            SAMPLE_GO_USAGE, updated=1_800_000_000, account_key=account_key
        )
        quota["account"] = "secret@example.com"
        quota["plan"] = "Go Pro"
        snapshot = USAGE._sync_safe_usage_payload({"opencode": {"ranges": {}, "quota": quota}})
        self.assertNotIn("quota", snapshot["opencode"])
        reading = snapshot["_opencode_go_quota"]
        serialized = json.dumps(snapshot)
        self.assertNotIn(secret, serialized)
        self.assertNotIn("secret@example.com", serialized)
        self.assertNotIn("Go Pro", serialized)
        self.assertEqual(reading["account_key"], account_key)
        self.assertEqual(reading["updated"], 1_800_000_000)
        self.assertEqual([w["id"] for w in reading["windows"]],
                         ["opencode-go-5h", "opencode-go-weekly", "opencode-go-monthly"])

        # Peer and stale readings must never be republished.
        self.assertNotIn(
            "_opencode_go_quota",
            USAGE._sync_safe_usage_payload({"opencode": {"quota": dict(quota, source="peer")}}),
        )
        self.assertNotIn(
            "_opencode_go_quota",
            USAGE._sync_safe_usage_payload({"opencode": {"quota": dict(quota, stale=True)}}),
        )

    def test_peer_opencode_go_quota_fallback_and_account_isolation(self):
        sync_dir = self.user_dir / "sync"
        sync_dir.mkdir()
        (self.user_dir / "config.json").write_text(
            json.dumps({"sync_dir": str(sync_dir), "device_id": "Mac"}), encoding="utf-8"
        )
        now = int(USAGE.time.time())
        self._write_peer_snapshot(sync_dir, "Mac mini", now - 60, api_key="oc_sk_account_a", used=44.0)
        self._write_peer_snapshot(sync_dir, "OldBox", now - USAGE._OPENCODE_GO_PEER_MAX_AGE - 5,
                                  api_key="oc_sk_account_a", used=99.0)
        self._write_peer_snapshot(sync_dir, "Mac", now - 5, api_key="oc_sk_account_a", used=88.0)

        # Signed-out machine adopts single unambiguous fresh peer reading without network calls.
        with mock.patch.object(USAGE, "_fetch_opencode_go_usage_json") as fetch:
            adopted = USAGE.scan_opencode_go_quota()
        fetch.assert_not_called()
        self.assertTrue(adopted["available"])
        self.assertEqual(adopted["source"], "peer")
        self.assertEqual(adopted["device"], "Mac mini")
        self.assertEqual(adopted["account_key"], USAGE._opencode_go_account_key("oc_sk_account_a"))
        self.assertEqual(adopted["windows"][0]["used_pct"], 44.0)

        # Adding a second fresh peer with a different account makes signed-out resolution ambiguous -> empty.
        self._write_peer_snapshot(sync_dir, "WorkPC", now - 30, api_key="oc_sk_account_b", used=12.0)
        self.assertEqual(USAGE.scan_opencode_go_quota(), {})

        # With local credentials for account A, a failed local fetch falls back to matching peer only.
        with mock.patch.dict(os.environ, {"OPENCODE_GO_API_KEY": "oc_sk_account_a"}), \
             mock.patch.object(USAGE, "_fetch_opencode_go_usage_json", side_effect=RuntimeError("offline")):
            matched = USAGE.scan_opencode_go_quota()
        self.assertEqual(matched["source"], "peer")
        self.assertEqual(matched["device"], "Mac mini")
        self.assertEqual(matched["windows"][0]["used_pct"], 44.0)

        # When OpenCode Go quota is explicitly disabled, peer readings are ignored too.
        with mock.patch.dict(os.environ, {"TOKEI_OPENCODE_GO_QUOTA": "0"}):
            self.assertEqual(USAGE.scan_opencode_go_quota(), {})


if __name__ == "__main__":
    unittest.main()
