"""Cross-platform checks for time-range sorting and token accounting pitfalls."""
import copy
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / "tests/fixtures/usage_card_sorting.json"
SRC = ROOT / "Tokei/Sources/Tokei"


def normalized_fixture():
    fixture = json.loads(FIXTURE.read_text(encoding="utf-8"))
    usage = fixture["usage"]
    empty = dict(hit=0, tokens=0, **{"in": 0}, out=0, cr=0, cw=0, cached=0,
                 reason=0, thoughts=0, cost=0, credits=0, requests=0,
                 sessions=0, tasks=0, completed=0, failed=0, models=[])
    keys = ("today", "yesterday", "week", "last_week", "month", "year")

    def fill(stat):
        for name in ("ranges", "reserve_ranges"):
            if name in stat:
                ranges = stat[name]
                for key in keys:
                    ranges[key] = {**copy.deepcopy(empty), **ranges.get(key, {})}
        for name in ("usage", "quota"):
            if name in stat:
                fill(stat[name])

    for provider in ("claude", "codex", "gemini", "grok", "hermes", "openclaw", "opencode"):
        usage.setdefault(provider, {"ranges": {}})
    usage["claude"].update(session_name="", session_total=0)
    for stat in usage.values():
        fill(stat)
    retained = {"claude", "codex", "codex_reserve", "gemini", "zcode", "pi", "opencode", "deepseek_harness"}
    fixture["cases"] = [case for case in fixture["cases"] if case["id"] in retained]
    for order in fixture["orders"]:
        order["ids"] = [item for item in order["ids"] if item in retained]
        order["expected"] = [item for item in order["expected"] if item in retained]
    return fixture


class UsageCardSortingTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "Swift app is macOS-only")
    def test_native_card_ordering(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "card-sort-check"
            fixture = Path(tmp) / "fixture.json"
            fixture.write_text(json.dumps(normalized_fixture()), encoding="utf-8")
            result = subprocess.run([
                "swiftc", "-parse-as-library", str(SRC / "Model.swift"),
                str(SRC / "L10n.swift"), str(SRC / "UsageCardOrdering.swift"),
                str(ROOT / "tests/swift/UsageCardOrderingCheck.swift"), "-o", str(binary),
            ], capture_output=True, text=True, cwd=ROOT)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(binary), str(fixture)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("usage card ordering checks passed", result.stdout)


if __name__ == "__main__":
    unittest.main()
