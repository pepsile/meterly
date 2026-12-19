"""Opt-in standalone launcher. The installed launcher is the trust anchor."""
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request

PIN = "179db3fe8b760ece94a5ebb3d559c2e26c66b022"
BASE = "https://github.com/pepsile/meterly/releases"
LATEST = BASE + "/latest/download/collector.json"
ROOT = Path(__file__).resolve().parent
TARGET = ROOT / "usage.30s.py"


def version(value):
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", value):
        raise ValueError("Expected stable version")
    return tuple(map(int, value.split(".")))


def script_version(data):
    match = re.search(rb"""^_COLLECTOR_VERSION\s*=\s*['"]([0-9.]+)['"]\s*$""", data, re.M)
    if not match:
        raise ValueError("Missing collector version")
    return match[1].decode()


def message(release, digest):
    version(release)
    if not re.fullmatch("[0-9a-f]{64}", digest):
        raise ValueError("Invalid digest")
    return f"Meterly standalone collector v1\n{release}\n{digest}\n".encode()


def verify(manifest):
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa

    cert = x509.load_der_x509_certificate(base64.b64decode(manifest["certificate"], validate=True))
    if cert.fingerprint(hashes.SHA1()).hex() != PIN:
        raise ValueError("Wrong release identity")
    key = cert.public_key()
    signature = base64.b64decode(manifest["signature"], validate=True)
    data = message(manifest["version"], manifest["sha256"])
    if isinstance(key, rsa.RSAPublicKey):
        key.verify(signature, data, padding.PKCS1v15(), hashes.SHA256())
    elif isinstance(key, ec.EllipticCurvePublicKey):
        key.verify(signature, data, ec.ECDSA(hashes.SHA256()))
    else:
        raise ValueError("Unsupported release key")


def fetch(url):
    limit = 65536 if url == LATEST else 8 * 1024 * 1024
    with urllib.request.urlopen(url, timeout=8) as response:
        data = response.read(limit + 1)
        if len(data) > limit or not response.url.startswith("https://"):
            raise ValueError("Invalid download")
        return data


def install(target):
    manifest = json.loads(fetch(LATEST))
    verify(manifest)
    release = manifest["version"]
    if version(release) <= version(script_version(target.read_bytes())):
        return False
    data = fetch(f"{BASE}/download/v{release}/usage.30s.py")
    if hashlib.sha256(data).hexdigest() != manifest["sha256"] or script_version(data) != release:
        raise ValueError("Wrong release content")
    with tempfile.TemporaryDirectory(dir=target.parent, ignore_cleanup_errors=True) as tmp:
        stage = Path(tmp) / target.name
        stage.write_bytes(data)
        shutil.copymode(target, stage)
        for name in ("pricing.json", "pricing_overrides.json"):
            source = target.parent / name
            if source.is_file():
                shutil.copyfile(source, stage.parent / name)
        probe = (
            "import runpy, sys; m = runpy.run_path(sys.argv[1]); "
            "sys.exit(0 if m.get('_COLLECTOR_VERSION') == sys.argv[2] "
            "and callable(m.get('sync_to_server')) else 1)"
        )
        subprocess.run([sys.executable, "-I", "-B", "-c", probe, str(stage), release],
                       cwd=tmp, env=dict(os.environ, HOME=tmp, USERPROFILE=tmp,
                                         APPDATA=tmp, LOCALAPPDATA=tmp, METERLY_SYNC_TOKEN=""),
                       check=True, timeout=15)
        backup = Path(tmp) / "previous"
        shutil.copy2(target, backup)
        os.replace(backup, target.with_suffix(".previous"))
        os.replace(stage, target)
    return True


def launch():
    stamp = ROOT / ".last-check"
    try:
        if not stamp.exists() or not 0 <= time.time() - stamp.stat().st_mtime < 86400:
            stamp.touch()
            subprocess.run([sys.executable, "-E", str(Path(__file__).resolve()), "--check"],
                           check=True, timeout=40)
            (ROOT / "update-error.txt").unlink(missing_ok=True)
    except (OSError, subprocess.SubprocessError) as exc:
        try:
            (ROOT / "update-error.txt").write_text(str(exc), encoding="utf-8")
        except OSError:
            pass
    return subprocess.call([sys.executable, str(TARGET), *sys.argv[1:]])


if __name__ == "__main__":
    if sys.argv[1:] == ["--check"]:
        print("Updated" if install(TARGET) else "Already current")
    else:
        sys.exit(launch())
