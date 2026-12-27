import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "Tokei/Sources/Tokei"


class InsightReportsTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "Native Swift app tests require macOS")
    def test_reports(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "InsightReportsCheck"
            subprocess.run(["swiftc", "-parse-as-library", SRC / "Model.swift", SRC / "L10n.swift",
                            SRC / "DisplayMoney.swift",
                            SRC / "InsightData.swift", SRC / "InsightReportMetrics.swift",
                            ROOT / "tests/swift/InsightReportsCheck.swift", "-o", binary], check=True)
            subprocess.run([binary], check=True)
