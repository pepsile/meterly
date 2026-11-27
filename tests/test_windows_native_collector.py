"""The collector only invokes Windows integrations through their opt-in gates."""
import importlib.util
from pathlib import Path
import sys
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("windows_collector_integration", ROOT / "usage.30s.py")
U = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = U
SPEC.loader.exec_module(U)


class WindowsCollectorTests(unittest.TestCase):
    def test_cli_disabled_never_loads_the_native_bridge(self):
        desktop = {"q5": 20}
        with mock.patch.object(U, "_IS_WINDOWS", True), \
                mock.patch.object(U, "_tokei_config", return_value={}), \
                mock.patch.object(U, "_claude_quota_from_environment", return_value=None), \
                mock.patch.object(U, "_scan_claude_plan_raw", return_value=desktop), \
                mock.patch.object(U, "_windows_native_bridge") as bridge:
            self.assertEqual(U.scan_claude_plan(), desktop)
        bridge.assert_not_called()

    def test_cli_enabled_passes_desktop_data_to_the_bridge(self):
        desktop = {"q5": 20}
        bridge = mock.Mock()
        bridge.fetch_claude_quota.return_value = {"q5": 30, "q7": 40}
        with mock.patch.object(U, "_IS_WINDOWS", True), \
                mock.patch.object(U, "_tokei_config", return_value={"claude_cli_quota_enabled": True}), \
                mock.patch.object(U, "_claude_quota_from_environment", return_value=None), \
                mock.patch.object(U, "_scan_claude_plan_raw", return_value=desktop), \
                mock.patch.object(U, "_windows_native_bridge", return_value=bridge):
            self.assertEqual(U.scan_claude_plan()["q7"], 40)
        bridge.fetch_claude_quota.assert_called_once_with(desktop)


if __name__ == "__main__":
    unittest.main()
