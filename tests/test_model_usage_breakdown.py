import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / "Tokei/Sources/Tokei"


class ModelUsageBreakdownTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "Native Swift app tests require macOS")
    def test_collected_model_cost_and_reasoning(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "model-usage-breakdown-check"
            subprocess.run(
                [
                    "swiftc",
                    "-parse-as-library",
                    "-module-cache-path", str(Path(tmp) / "module-cache"),
                    *(str(SOURCES / name) for name in ("Model.swift", "L10n.swift", "ModelUsageBreakdown.swift")),
                    str(ROOT / "tests/swift/ModelUsageBreakdownCheck.swift"),
                    "-o", str(binary),
                ],
                check=True,
                cwd=ROOT,
            )
            result = subprocess.run([str(binary)], check=True, capture_output=True, text=True)
            self.assertIn("model usage breakdown checks passed", result.stdout)
