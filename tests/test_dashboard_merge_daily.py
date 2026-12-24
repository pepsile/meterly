import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "Tokei/Sources/Tokei"


def source_block(source: str, marker: str) -> str:
    start = source.index(marker)
    opening = source.index("{", start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


@unittest.skipUnless(sys.platform == "darwin", "Native Swift app tests require macOS")
class DashboardMergeDailyTests(unittest.TestCase):
    def test_merge_daily_gemini_optional_combinations(self):
        dashboard = (SRC / "DashboardView.swift").read_text(encoding="utf-8")
        template = (ROOT / "tests/swift/DashboardMergeDailyCheck.swift.in").read_text(encoding="utf-8")
        source = template.replace(
            "/* PRODUCTION_DAILY_COST */",
            source_block(dashboard, "struct DailyCost: Codable, Identifiable"),
        ).replace(
            "/* PRODUCTION_MERGE_DAILY */",
            source_block(dashboard, "static func mergeDaily("),
        )
        env = os.environ.copy()
        compatible_sdk = Path("/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk")
        if "SDKROOT" not in env and compatible_sdk.is_dir():
            env["SDKROOT"] = str(compatible_sdk)
        with tempfile.TemporaryDirectory(prefix="tokei-merge-daily-") as tmp:
            swift = Path(tmp) / "check.swift"
            binary = Path(tmp) / "check"
            swift.write_text(source, encoding="utf-8")
            compiled = subprocess.run(
                ["swiftc", "-parse-as-library", str(swift), "-o", str(binary)],
                capture_output=True, text=True, env=env, timeout=60,
            )
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            result = subprocess.run(
                [str(binary)], capture_output=True, text=True, env=env, timeout=30,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("dashboard mergeDaily checks passed", result.stdout)


if __name__ == "__main__":
    unittest.main()
