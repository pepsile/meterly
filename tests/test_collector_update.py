import datetime as dt
import json
import plistlib
import runpy
from pathlib import Path
import subprocess
import sys

import pytest
pytest.importorskip("cryptography")
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.serialization import pkcs12

from scripts import collector_update as update
from scripts.sign_collector import sign


def script(version):
    return f"_COLLECTOR_VERSION = '{version}'\ndef sync_to_server(): return 0\n".encode()


@pytest.fixture
def release(tmp_path, monkeypatch):
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    now = dt.datetime.now(dt.timezone.utc)
    name = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, 'test')])
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
            .public_key(key.public_key()).serial_number(1)
            .not_valid_before(now).not_valid_after(now + dt.timedelta(days=1))
            .sign(key, hashes.SHA256()))
    monkeypatch.setattr(update, 'PIN', cert.fingerprint(hashes.SHA1()).hex())
    p12 = pkcs12.serialize_key_and_certificates(b'test', key, cert, None,
                                       serialization.BestAvailableEncryption(b'test'))
    target = tmp_path / 'usage.30s.py'
    target.write_bytes(script('1.1.9'))
    (tmp_path / 'config.json').write_text('keep')
    def prepare(data):
        tag = 'v' + update.script_version(data)
        manifest = sign(p12, b'test', tag, data)
        def fetch(url):
            if url == update.LATEST:
                return json.dumps(manifest).encode()
            assert url == update.BASE + f'/download/{tag}/usage.30s.py'
            return data
        monkeypatch.setattr(update, 'fetch', fetch)
        return manifest
    return target, prepare


def test_upgrade_and_no_downgrade(release):
    target, prepare = release
    prepare(script('1.1.10'))
    assert update.install(target)
    assert target.read_bytes() == script('1.1.10')
    assert target.with_suffix('.previous').read_bytes() == script('1.1.9')
    assert not update.install(target)
    target.write_bytes(script('2.0.0'))
    assert not update.install(target)
    assert target.read_bytes() == script('2.0.0')


@pytest.mark.parametrize('failure', ['pin', 'signature', 'content', 'startup', 'replace', 'network'])
def test_fail_closed(release, monkeypatch, failure):
    target, prepare = release
    data = script('1.1.10')
    manifest = prepare(data + (b'raise RuntimeError()' if failure == 'startup' else b''))
    if failure == 'pin':
        monkeypatch.setattr(update, 'PIN', '0' * 40)
    elif failure == 'signature':
        manifest['sha256'] = '0' * 64
    elif failure == 'content':
        fetch = update.fetch
        monkeypatch.setattr(update, 'fetch', lambda u: fetch(u) if u == update.LATEST else b'bad')
    elif failure == 'replace':
        replace = update.os.replace
        def fail(src, dst):
            if dst == target:
                raise PermissionError()
            replace(src, dst)
        monkeypatch.setattr(update.os, 'replace', fail)
    elif failure == 'network':
        def offline(url):
            raise TimeoutError()
        monkeypatch.setattr(update, 'fetch', offline)
    with pytest.raises(Exception):
        update.install(target)
    assert target.read_bytes() == script('1.1.9')
    assert (target.parent / 'config.json').read_text() == 'keep'
    subprocess.run([sys.executable, str(target)], check=True)


def test_failed_check_still_runs_sync_and_throttles(tmp_path, monkeypatch):
    target = tmp_path / 'usage.30s.py'
    target.write_text("import sys; sys.exit(23 if sys.argv[1:] == ['--sync'] else 1)")
    monkeypatch.setattr(update, 'TARGET', target)
    monkeypatch.setattr(update, 'ROOT', tmp_path)
    monkeypatch.setattr(sys, 'argv', ['collector_update.py', '--sync'])
    calls = []
    def timeout(*args, **kwargs):
        calls.append(args)
        raise subprocess.TimeoutExpired('check', 40)
    monkeypatch.setattr(subprocess, 'run', timeout)
    assert update.launch() == 23
    assert update.launch() == 23
    assert len(calls) == 1
    assert (tmp_path / 'update-error.txt').exists()


def test_macos_opt_in_and_disable(tmp_path):
    installer = runpy.run_path(str(Path(update.__file__).with_name('install-collector.py')))
    source = tmp_path / 'unpacked'
    source.mkdir()
    for name in ('collector_update.py', 'usage.30s.py', 'pricing.json', 'pricing_overrides.json'):
        (source / name).write_text('sample')
    for enabled in (False, True, False):
        agent = installer['install'](source, tmp_path, enabled)
        job = plistlib.loads(agent.read_bytes())
        entry = Path(job['ProgramArguments'][1])
        assert entry.name == ('collector_update.py' if enabled else 'usage.30s.py')
        assert job['ProgramArguments'][2] == '--sync'
        assert job['StartInterval'] == 300
        pricing = entry.with_name('pricing_overrides.json')
        if enabled:
            pricing.write_text('keep')
    assert pricing.read_text() == 'keep'


def test_release_tag_mismatch_and_prerelease():
    with pytest.raises(ValueError, match='release tag'):
        sign(b'', b'', 'v1.1.11', script('1.1.10'))
    with pytest.raises(ValueError, match='stable'):
        update.message('1.2.0-rc1', '0' * 64)


def test_real_collector_staged_startup(release):
    target, prepare = release
    root = Path(__file__).resolve().parents[1]
    data = (root / target.name).read_bytes()
    target.write_bytes(script('0.0.0'))
    for name in ('pricing.json', 'pricing_overrides.json'):
        (target.parent / name).write_bytes((root / name).read_bytes())
    prepare(data)
    assert update.install(target)
    assert target.read_bytes() == data
