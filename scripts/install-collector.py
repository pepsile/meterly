"""Install the standalone macOS launch agent from the extracted collector ZIP."""
import argparse
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile

LABEL = "com.meterly.standalone-collector"


def install(source, home, auto_update):
    if auto_update:
        import cryptography.x509  # Check before changing the existing installation.
    root = home / "Library/Application Support/Meterly-Collector"
    agent = home / "Library/LaunchAgents" / (LABEL + ".plist")
    root.mkdir(parents=True, exist_ok=True)
    agent.parent.mkdir(parents=True, exist_ok=True)
    entry = "collector_update.py" if auto_update else "usage.30s.py"
    job = dict(Label=LABEL, ProgramArguments=[sys.executable, str(root / entry), "--sync"],
               StartInterval=300, RunAtLoad=True)
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        for name in ("collector_update.py", "pricing.json", "pricing_overrides.json", "usage.30s.py"):
            if name.endswith(".json") and (root / name).exists():
                continue
            shutil.copyfile(source / name, Path(tmp) / name)
        for path in Path(tmp).iterdir():
            os.replace(path, root / path.name)
    with tempfile.TemporaryDirectory(dir=agent.parent) as tmp:
        staged = Path(tmp) / agent.name
        staged.write_bytes(plistlib.dumps(job))
        os.replace(staged, agent)
    return agent


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--auto-update", action="store_true")
    args = parser.parse_args()
    if sys.platform != "darwin" or sys.version_info < (3, 10) or os.getuid() == 0:
        parser.error("Run as the logged-in macOS user with Python 3.10+")
    agent = install(Path(__file__).resolve().parent, Path.home(), args.auto_update)
    domain = f"gui/{os.getuid()}"
    subprocess.run(["launchctl", "bootout", domain + "/" + LABEL], check=False)
    subprocess.run(["launchctl", "bootstrap", domain, str(agent)], check=True)
