import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "Tokei/Sources/Tokei"


@unittest.skipUnless(sys.platform == "darwin", "macOS app")
class DisplayCurrencyTests(unittest.TestCase):
    def test_conversion_and_cache(self):
        with tempfile.TemporaryDirectory() as tmp:
            check = Path(tmp) / "currency-check"
            subprocess.run(["swiftc", "-parse-as-library", SRC / "DisplayMoney.swift",
                            SRC / "ExchangeRate.swift", ROOT / "tests/swift/DisplayCurrencyCheck.swift",
                            "-o", check], check=True)
            subprocess.run([check], check=True)
