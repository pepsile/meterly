import gzip
import hashlib
import importlib.util
import json
import os
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("sync_server", ROOT / "server" / "sync_server.py")
sync_server = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(sync_server)

TOKEN = "t" * 40


class SyncServerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.start()

    def tearDown(self):
        self.stop()
        self.tmp.cleanup()

    def start(self):
        self.server = sync_server.make_server("127.0.0.1", 0, self.tmp.name, TOKEN)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.base = f"http://127.0.0.1:{self.server.server_address[1]}"

    def stop(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()

    def request(self, method, path, body=None, headers=None, token=TOKEN):
        all_headers = dict(headers or {})
        if token is not None:
            all_headers["Authorization"] = f"Bearer {token}"
        req = urllib.request.Request(self.base + path, data=body, method=method, headers=all_headers)
        try:
            with urllib.request.urlopen(req) as resp:
                return resp.status, dict(resp.headers), resp.read()
        except urllib.error.HTTPError as error:
            return error.code, dict(error.headers), error.read()

    def put(self, device, payload, gz=True):
        raw = json.dumps(payload).encode()
        headers = {"Content-Type": "application/json"}
        if gz:
            headers["Content-Encoding"] = "gzip"
            raw_body = gzip.compress(raw)
        else:
            raw_body = raw
        return self.request("PUT", f"/v1/devices/{urllib.request.quote(device, safe='')}", raw_body, headers)

    def test_health_needs_no_token(self):
        status, _, body = self.request("GET", "/healthz", token=None)
        self.assertEqual((status, body), (200, b"ok\n"))

    def test_rejects_missing_or_wrong_token(self):
        self.assertEqual(self.request("GET", "/v1/devices", token=None)[0], 401)
        self.assertEqual(self.request("GET", "/v1/devices", token="x" * 40)[0], 401)

    def test_round_trip_with_etag(self):
        payload = {"_ts": 100, "claude": {"cost": 1.5}, "名字": "中文"}
        status, _, body = self.put("Mac", payload)
        self.assertEqual(status, 200)
        entry = json.loads(body)
        raw = json.dumps(payload).encode()
        self.assertEqual(entry["etag"], hashlib.sha256(raw).hexdigest())
        self.assertEqual(entry["ts"], 100)

        status, headers, body = self.request("GET", "/v1/devices/Mac", headers={"Accept-Encoding": "gzip"})
        self.assertEqual(status, 200)
        self.assertEqual(headers["Content-Encoding"], "gzip")
        self.assertEqual(json.loads(gzip.decompress(body)), payload)

        status, headers, body = self.request("GET", "/v1/devices/Mac")
        self.assertNotIn("Content-Encoding", headers)
        self.assertEqual(json.loads(body), payload)

        status, _, _ = self.request("GET", "/v1/devices/Mac", headers={"If-None-Match": headers["ETag"]})
        self.assertEqual(status, 304)

    def test_list_and_plain_upload(self):
        self.put("Mac", {"_ts": 1})
        self.put("home", {"_ts": 2}, gz=False)
        status, _, body = self.request("GET", "/v1/devices")
        self.assertEqual(status, 200)
        devices = json.loads(body)["devices"]
        self.assertEqual([d["id"] for d in devices], ["home", "Mac"])
        self.assertEqual([d["ts"] for d in devices], [2, 1])

    def test_identical_upload_keeps_original_timestamp(self):
        _, _, first = self.put("Mac", {"_ts": 1})
        _, _, second = self.put("Mac", {"_ts": 1})
        self.assertEqual(json.loads(first)["updated_at"], json.loads(second)["updated_at"])

    def test_case_variant_name_conflicts(self):
        self.put("Mac", {"_ts": 1})
        status, _, _ = self.put("mac", {"_ts": 2})
        self.assertEqual(status, 409)

    def test_rejects_invalid_payloads_and_ids(self):
        self.assertEqual(self.put("Mac", [1, 2])[0], 400)
        self.assertEqual(self.put("Mac", {"ts": 1})[0], 400)
        self.assertEqual(self.put("Mac", {"_ts": True})[0], 400)
        self.assertEqual(self.put("a/b", {"_ts": 1})[0], 400)
        self.assertEqual(self.put("..", {"_ts": 1})[0], 400)
        self.assertEqual(self.put("x" * 129, {"_ts": 1})[0], 400)
        status, _, _ = self.request("PUT", "/v1/devices/Mac", b"not gzip",
                                    {"Content-Encoding": "gzip"})
        self.assertEqual(status, 400)
        status, _, _ = self.request("PUT", "/v1/devices/Mac", b"{}", {"Content-Encoding": "br"})
        self.assertEqual(status, 415)

    def test_rejects_gzip_bomb(self):
        bomb = gzip.compress(b"{" + b" " * (sync_server.MAX_JSON_BYTES + 10) + b"}")
        status, _, body = self.request("PUT", "/v1/devices/Mac", bomb, {"Content-Encoding": "gzip"})
        self.assertEqual(status, 400)
        self.assertIn(b"too large", body)

    def test_delete(self):
        self.put("Old", {"_ts": 1})
        self.assertEqual(self.request("DELETE", "/v1/devices/Old")[0], 204)
        self.assertEqual(self.request("GET", "/v1/devices/Old")[0], 404)
        self.assertEqual(self.request("DELETE", "/v1/devices/Old")[0], 404)

    def test_index_survives_restart(self):
        self.put("Mac", {"_ts": 5, "x": 1})
        self.stop()
        self.start()
        _, _, body = self.request("GET", "/v1/devices")
        devices = json.loads(body)["devices"]
        self.assertEqual([(d["id"], d["ts"]) for d in devices], [("Mac", 5)])
        self.assertFalse([n for n in os.listdir(self.tmp.name) if n.startswith(".tmp-")])

    def test_short_token_refused(self):
        with self.assertRaises(ValueError):
            sync_server.make_server("127.0.0.1", 0, self.tmp.name, "short")


if __name__ == "__main__":
    unittest.main()
