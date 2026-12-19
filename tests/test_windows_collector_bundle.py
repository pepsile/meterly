import os
import subprocess
from pathlib import Path
from zipfile import ZipFile

import pytest

ROOT = Path(__file__).resolve().parents[1]


@pytest.mark.skipif(os.name == "nt", reason="The distributor builds the ZIP on a POSIX host")
def test_bundle_contains_the_collector_and_both_pricing_files(tmp_path):
    bundle = tmp_path / "Windows collector.zip"
    subprocess.run(["bash", str(ROOT / "scripts/windows/build-bundle.sh"), str(bundle)], check=True)
    sources = {
        "collector_update.py": ROOT / "scripts/collector_update.py",
        "install-collector.py": ROOT / "scripts/install-collector.py",
        "install-collector.ps1": ROOT / "scripts/windows/install-collector.ps1",
        "usage.30s.py": ROOT / "usage.30s.py",
        "pricing.json": ROOT / "pricing.json",
        "pricing_overrides.json": ROOT / "pricing_overrides.json",
    }
    with ZipFile(bundle) as archive:
        assert sorted(archive.namelist()) == sorted(sources)
        for name, source in sources.items():
            assert archive.read(name) == source.read_bytes()
        # Windows PowerShell 5.1 uses the BOM to recognize UTF-8 script literals.
        assert archive.read("install-collector.ps1").startswith(b"\xef\xbb\xbf")
