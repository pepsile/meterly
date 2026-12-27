import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


@unittest.skipUnless(sys.platform == "darwin", "Requires AppKit")
class DeviceMenuTests(unittest.TestCase):
    def test_device_snapshots_and_combined_metrics(self):
        root = Path(__file__).resolve().parents[1]
        src = root / "Tokei/Sources/Tokei"
        files = ("Model DisplayMoney L10n SubscriptionQuotaState DeviceScope QuotaDetail MenuBarTokens MenuBarStyle "
                 "BrandMarkGeometry MenuBarProviderLogo SyncManager DeviceOverview").split()
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "DeviceMenuCheck"
            subprocess.run(["swiftc", "-parse-as-library", *(src / f"{name}.swift" for name in files),
                            root / "tests/swift/SyncManagerProviderConfigTypes.swift",
                            root / "tests/swift/DeviceMenuCheck.swift", "-o", binary], check=True)
            subprocess.run([binary, tmp], check=True)
