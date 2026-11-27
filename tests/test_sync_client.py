import json
import os
import subprocess
import sys
import threading
from urllib.request import Request, urlopen

import pytest

from test_sync_server import ROOT, TOKEN, sync_server


@pytest.fixture
def sync_service(tmp_path):
    with sync_server.make_server("127.0.0.1", 0, tmp_path / "server", TOKEN) as server:
        uploads = []
        handler = server.RequestHandlerClass
        original = handler.do_PUT

        def count_upload(self):
            uploads.append(self.path)
            original(self)

        handler.do_PUT = count_upload
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}", uploads
        finally:
            server.shutdown()
            thread.join()


def device_home(tmp_path, device_id, base):
    home = tmp_path / device_id
    state = home / ".tokei"
    state.mkdir(parents=True)
    (state / "config.json").write_text(json.dumps({
        "sync_url": base, "device_id": device_id,
        "sync_dir": "~/同步 快照", "auto_sync": True,
    }), encoding="utf-8")
    env = {key: value for key, value in os.environ.items()
           if not key.startswith(("TOKEI_", "CODEX_", "CLAUDE_", "PI_CODING_", "GROK_", "T3CODE_", "OPENCODE_"))}
    env.update(HOME=str(home), USERPROFILE=str(home), APPDATA=str(home / "Roaming"),
               LOCALAPPDATA=str(home / "Local"), METERLY_SYNC_TOKEN=TOKEN, NO_PROXY="127.0.0.1")
    return env, home / "同步 快照"


def run_sync(env, expected=0):
    result = subprocess.run([sys.executable, str(ROOT / "usage.30s.py"), "--sync"],
                            env=env, capture_output=True, timeout=60, encoding="utf-8")
    assert result.returncode == expected, (result.stdout, result.stderr)
    lines = (result.stdout + result.stderr).splitlines()
    assert len(lines) == 1
    assert env["METERLY_SYNC_TOKEN"] not in lines[0]
    return lines[0]


def test_two_devices_deduplicate_and_remove_retired_peer(tmp_path, sync_service):
    base, uploads = sync_service
    env_a, dir_a = device_home(tmp_path, "办公室 Mac", base)
    env_b, dir_b = device_home(tmp_path, "Windows", base)
    git = dir_a / ".git"
    git.mkdir(parents=True)
    (git / "HEAD").write_text("legacy marker", encoding="utf-8")
    (dir_a / "notes.json").write_text('{"note":true}', encoding="utf-8")

    assert run_sync(env_a) == "同步完成：上传 1，下载 0，清理 0"
    assert run_sync(env_b) == "同步完成：上传 1，下载 1，清理 0"
    assert run_sync(env_a) == "同步完成：上传 0，下载 1，清理 0"
    for name in ("办公室 Mac.json", "Windows.json"):
        assert (dir_a / name).read_bytes() == (dir_b / name).read_bytes()
    assert len(uploads) == 2

    peer = dir_a / "Windows.json"
    peer.write_bytes(b"corrupt local copy")
    assert run_sync(env_a) == "同步完成：上传 0，下载 1，清理 0"
    assert peer.read_bytes() == (dir_b / peer.name).read_bytes()
    assert len(uploads) == 2

    req = Request(base + "/v1/devices/Windows", method="DELETE",
                  headers={"Authorization": f"Bearer {TOKEN}"})
    with urlopen(req, timeout=5) as response:
        assert response.status == 204
    assert run_sync(env_a) == "同步完成：上传 0，下载 0，清理 1"
    assert not peer.exists()
    assert (dir_a / "办公室 Mac.json").is_file()
    assert (dir_a / "notes.json").is_file()
    assert (git / "HEAD").read_text(encoding="utf-8") == "legacy marker"


def test_auth_failure_leaves_peer_cache_intact(tmp_path, sync_service):
    base, uploads = sync_service
    env, directory = device_home(tmp_path, "Windows", base)
    directory.mkdir()
    peer = directory / "cached.json"
    peer.write_text('{"_ts":1}', encoding="utf-8")
    env["METERLY_SYNC_TOKEN"] = "wrong-credential"
    assert "拒绝访问" in run_sync(env, expected=21)
    assert peer.is_file()
    assert uploads == []


def test_lock_blocks_second_process_until_closed(tmp_path, sync_service):
    base, uploads = sync_service
    env, directory = device_home(tmp_path, "Windows", base)
    lock_path = tmp_path / "Windows" / ".tokei" / "sync.lock"
    with lock_path.open("a+b") as lock:
        if os.name == "nt":
            import msvcrt
            msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
        else:
            import fcntl
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        assert "另一同步任务" in run_sync(env, expected=24)
        assert not directory.exists()
    assert "上传 1" in run_sync(env)
    assert len(uploads) == 1
