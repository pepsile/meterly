"""Release CI only. Sign the version and collector digest with the app identity."""
import base64
import hashlib
import json
import os
from pathlib import Path
import sys

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa
from cryptography.hazmat.primitives.serialization import pkcs12

from scripts import collector_update as update


def sign(p12, password, tag, data):
    release = update.script_version(data)
    if tag != "v" + release:
        raise ValueError("Collector version differs from release tag")
    digest = hashlib.sha256(data).hexdigest()
    message = update.message(release, digest)
    key, cert, _ = pkcs12.load_key_and_certificates(p12, password)
    if isinstance(key, rsa.RSAPrivateKey):
        signature = key.sign(message, padding.PKCS1v15(), hashes.SHA256())
    elif isinstance(key, ec.EllipticCurvePrivateKey):
        signature = key.sign(message, ec.ECDSA(hashes.SHA256()))
    else:
        raise ValueError("Unsupported release key")
    manifest = dict(version=release, sha256=digest,
                    certificate=base64.b64encode(cert.public_bytes(serialization.Encoding.DER)).decode(),
                    signature=base64.b64encode(signature).decode())
    update.verify(manifest)
    return manifest


if __name__ == "__main__":
    print(json.dumps(sign(Path(sys.argv[1]).read_bytes(), os.environ["MACOS_SIGNING_P12_PASSWORD"].encode(),
                          sys.argv[2], Path("usage.30s.py").read_bytes())))
