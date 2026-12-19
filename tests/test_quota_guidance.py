import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "Tokei/Sources/Tokei"


class QuotaGuidanceTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "Native Swift app tests require macOS")
    def test_quota_guidance(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "QuotaGuidanceCheck"
            subprocess.run(["swiftc", "-parse-as-library", SRC / "L10n.swift",
                            SRC / "SubscriptionQuotaState.swift", SRC / "QuotaGuidance.swift",
                            ROOT / "tests/swift/QuotaGuidanceCheck.swift", "-o", binary], check=True)
            subprocess.run([binary], check=True)
