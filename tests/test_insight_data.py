from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / 'Tokei/Sources/Tokei'


@unittest.skipUnless(sys.platform == 'darwin', 'Native Swift checks require macOS')
class InsightDataTests(unittest.TestCase):
    def test_aggregation_and_export(self):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'insights'
            subprocess.run(['swiftc', '-parse-as-library', SRC / 'Model.swift', SRC / 'L10n.swift',
                            SRC / "DisplayMoney.swift",
                            SRC / 'InsightData.swift', ROOT / 'tests/swift/InsightDataCheck.swift',
                            '-o', exe], check=True)
            subprocess.run([exe], check=True)
