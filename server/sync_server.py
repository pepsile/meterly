#!/usr/bin/env python3
"""Meterly multi-device sync server.

Each device owns exactly one snapshot (the same JSON the client used to commit
to the Git sync repo). The server keeps only the latest copy per device, so
there is no history to grow and a sync is a couple of small HTTP requests.

API (all /v1 routes need `Authorization: Bearer <token>`):
  GET    /healthz             -> 200 "ok" (no auth, for probes)
  GET    /v1/devices          -> {"devices": [{"id", "etag", "ts", "size", "updated_at"}]}
  GET    /v1/devices/<id>     -> snapshot JSON (gzip when accepted); ETag / If-None-Match
  PUT    /v1/devices/<id>     -> body: JSON object with integer "_ts", optionally gzip-encoded
  DELETE /v1/devices/<id>     -> forget a retired device

The ETag is the SHA-256 of the uncompressed JSON bytes, so a client can hash
its local snapshot and skip uploads/downloads without any extra round trip.

Configuration comes from the environment:
  METERLY_SYNC_TOKEN   shared bearer token (required, >= 32 chars)
  METERLY_SYNC_DATA    data directory (default: $STATE_DIRECTORY or ./data)
  METERLY_SYNC_HOST    bind address (default 127.0.0.1; nginx terminates TLS)
  METERLY_SYNC_PORT    bind port (default 8795)
"""

import gzip
import hashlib
import hmac
import json
import os
import sys
import tempfile
import threading
import time
import zlib
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote

MAX_BODY_BYTES = 16 * 1024 * 1024
MAX_JSON_BYTES = 64 * 1024 * 1024
MAX_ID_CHARS = 128
DEVICES_PREFIX = "/v1/devices"


# ---------------------------------------------------------------------------
# Pure helpers


def valid_device_id(raw):
    """Mirror the client's rule (SyncManager.validDeviceID) so both sides agree."""
    value = raw.strip()
    if not value or value in (".", "..") or len(value) > MAX_ID_CHARS:
        return None
    if any(ord(ch) < 32 or ord(ch) == 127 or ch in "/\\" for ch in value):
        return None
    return value


def device_key(device_id):
    # The client treats device names case-insensitively; hashing the casefolded
    # name also keeps arbitrary Unicode out of file names.
    return hashlib.sha256(device_id.casefold().encode("utf-8")).hexdigest()


def decompress_limited(data, limit):
    decoder = zlib.decompressobj(wbits=16 + zlib.MAX_WBITS)
    out = decoder.decompress(data, limit + 1)
    if len(out) > limit or decoder.unconsumed_tail:
        raise ValueError("decompressed body too large")
    if not decoder.eof:
        raise ValueError("truncated gzip body")
    if decoder.unused_data:
        raise ValueError("trailing data after gzip body")
    return out


def parse_snapshot(raw):
    try:
        payload = json.loads(raw)
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ValueError(f"invalid JSON: {error}") from None
    if not isinstance(payload, dict):
        raise ValueError("snapshot must be a JSON object")
    ts = payload.get("_ts")
    if not isinstance(ts, int) or isinstance(ts, bool):
        raise ValueError("snapshot needs an integer _ts")
    return ts


def entry_for(device_id, raw, updated_at):
    return {
        "id": device_id,
        "etag": hashlib.sha256(raw).hexdigest(),
        "ts": parse_snapshot(raw),
        "size": len(raw),
        "updated_at": int(updated_at),
    }


# ---------------------------------------------------------------------------
# Storage: <key>.json.gz holds the snapshot, <key>.id holds the display name.


def atomic_write(directory, name, data):
    fd, tmp = tempfile.mkstemp(prefix=".tmp-", dir=directory)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp, os.path.join(directory, name))
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise


def load_index(directory):
    """Rebuild the index from disk so a crash between two writes self-heals."""
    index = {}
    for name in sorted(os.listdir(directory)):
        if not name.endswith(".id"):
            continue
        key = name[:-3]
        data_path = os.path.join(directory, key + ".json.gz")
        try:
            with open(os.path.join(directory, name), encoding="utf-8") as handle:
                device_id = handle.read()
            with open(data_path, "rb") as handle:
                raw = decompress_limited(handle.read(), MAX_JSON_BYTES)
            index[key] = entry_for(device_id, raw, os.path.getmtime(data_path))
        except (OSError, ValueError) as error:
            print(f"skipping unreadable device {key}: {error}", file=sys.stderr)
    return index


def make_store(directory):
    os.makedirs(directory, mode=0o700, exist_ok=True)
    return {"dir": directory, "lock": threading.Lock(), "index": load_index(directory)}


def store_put(store, device_id, raw):
    """Returns (status, entry); refuses a case-variant of an existing name."""
    key = device_key(device_id)
    entry = entry_for(device_id, raw, time.time())
    with store["lock"]:
        current = store["index"].get(key)
        if current and current["id"] != device_id:
            return HTTPStatus.CONFLICT, current
        if current and current["etag"] == entry["etag"]:
            return HTTPStatus.OK, current
        # mtime=0 keeps the compressed bytes stable for identical snapshots.
        atomic_write(store["dir"], key + ".json.gz", gzip.compress(raw, compresslevel=6, mtime=0))
        if not current:
            atomic_write(store["dir"], key + ".id", device_id.encode("utf-8"))
        store["index"][key] = entry
        return HTTPStatus.OK, entry


def store_get(store, device_id):
    key = device_key(device_id)
    with store["lock"]:
        entry = store["index"].get(key)
        if not entry:
            return None, None
        with open(os.path.join(store["dir"], key + ".json.gz"), "rb") as handle:
            return entry, handle.read()


def store_delete(store, device_id):
    key = device_key(device_id)
    with store["lock"]:
        if store["index"].pop(key, None) is None:
            return False
        for suffix in (".id", ".json.gz"):
            try:
                os.unlink(os.path.join(store["dir"], key + suffix))
            except FileNotFoundError:
                pass
        return True


def store_list(store):
    with store["lock"]:
        return sorted(store["index"].values(), key=lambda entry: entry["id"].casefold())


# ---------------------------------------------------------------------------
# HTTP


def make_handler(store, token):
    expected = ("Bearer " + token).encode("utf-8")

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        server_version = "MeterlySync/1"
        sys_version = ""

        def log_message(self, fmt, *args):
            # Paths carry only device names; never log headers (the token).
            sys.stderr.write("%s %s\n" % (self.address_string(), fmt % args))

        def send_json(self, status, payload, extra_headers=()):
            body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            for name, value in extra_headers:
                self.send_header(name, value)
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)

        def send_error_json(self, status, message):
            self.send_json(status, {"error": message})

        def authorized(self):
            supplied = self.headers.get("Authorization", "").encode("utf-8")
            if hmac.compare_digest(supplied, expected):
                return True
            self.send_json(HTTPStatus.UNAUTHORIZED, {"error": "unauthorized"},
                           [("WWW-Authenticate", 'Bearer realm="meterly-sync"')])
            return False

        def route(self):
            """Returns (kind, device_id) or None after an error response."""
            path = self.path.split("?", 1)[0]
            if path == DEVICES_PREFIX:
                return "collection", None
            if path.startswith(DEVICES_PREFIX + "/"):
                device_id = valid_device_id(unquote(path[len(DEVICES_PREFIX) + 1:]))
                if device_id is None:
                    self.send_error_json(HTTPStatus.BAD_REQUEST, "invalid device id")
                    return None
                return "device", device_id
            self.send_error_json(HTTPStatus.NOT_FOUND, "not found")
            return None

        def read_body(self):
            length = self.headers.get("Content-Length")
            if length is None or not length.isdigit():
                self.send_error_json(HTTPStatus.LENGTH_REQUIRED, "Content-Length required")
                return None
            if int(length) > MAX_BODY_BYTES:
                self.send_error_json(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, "body too large")
                self.close_connection = True
                return None
            return self.rfile.read(int(length))

        def do_GET(self):
            if self.path == "/healthz":
                body = b"ok\n"
                self.send_response(HTTPStatus.OK)
                self.send_header("Content-Type", "text/plain")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            if not self.authorized():
                return
            target = self.route()
            if target is None:
                return
            kind, device_id = target
            if kind == "collection":
                self.send_json(HTTPStatus.OK, {"devices": store_list(store)})
                return
            entry, compressed = store_get(store, device_id)
            if entry is None:
                self.send_error_json(HTTPStatus.NOT_FOUND, "unknown device")
                return
            etag = f'"{entry["etag"]}"'
            if etag in [tag.strip() for tag in self.headers.get("If-None-Match", "").split(",")]:
                self.send_response(HTTPStatus.NOT_MODIFIED)
                self.send_header("ETag", etag)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            accepts_gzip = "gzip" in self.headers.get("Accept-Encoding", "").lower()
            body = compressed if accepts_gzip else gzip.decompress(compressed)
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            if accepts_gzip:
                self.send_header("Content-Encoding", "gzip")
            self.send_header("Vary", "Accept-Encoding")
            self.send_header("ETag", etag)
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_PUT(self):
            if not self.authorized():
                return
            target = self.route()
            if target is None:
                return
            kind, device_id = target
            if kind != "device":
                self.send_error_json(HTTPStatus.METHOD_NOT_ALLOWED, "PUT needs a device id")
                return
            body = self.read_body()
            if body is None:
                return
            encoding = self.headers.get("Content-Encoding", "identity").strip().lower()
            try:
                if encoding == "gzip":
                    raw = decompress_limited(body, MAX_JSON_BYTES)
                elif encoding == "identity":
                    raw = body
                else:
                    self.send_error_json(HTTPStatus.UNSUPPORTED_MEDIA_TYPE, "unsupported Content-Encoding")
                    return
                status, entry = store_put(store, device_id, raw)
            except (ValueError, zlib.error) as error:
                self.send_error_json(HTTPStatus.BAD_REQUEST, str(error))
                return
            if status == HTTPStatus.CONFLICT:
                self.send_error_json(status, f'device name differs only in case from "{entry["id"]}"')
                return
            self.send_json(status, entry, [("ETag", f'"{entry["etag"]}"')])

        def do_DELETE(self):
            if not self.authorized():
                return
            target = self.route()
            if target is None:
                return
            kind, device_id = target
            if kind != "device":
                self.send_error_json(HTTPStatus.METHOD_NOT_ALLOWED, "DELETE needs a device id")
                return
            if store_delete(store, device_id):
                self.send_response(HTTPStatus.NO_CONTENT)
                self.send_header("Content-Length", "0")
                self.end_headers()
            else:
                self.send_error_json(HTTPStatus.NOT_FOUND, "unknown device")

    return Handler


def make_server(host, port, data_dir, token):
    if len(token) < 32:
        raise ValueError("METERLY_SYNC_TOKEN must be at least 32 characters")
    server = ThreadingHTTPServer((host, port), make_handler(make_store(data_dir), token))
    server.daemon_threads = True
    return server


def main():
    token = os.environ.get("METERLY_SYNC_TOKEN", "")
    data_dir = os.environ.get("METERLY_SYNC_DATA") or os.environ.get("STATE_DIRECTORY") or "data"
    host = os.environ.get("METERLY_SYNC_HOST", "127.0.0.1")
    port = int(os.environ.get("METERLY_SYNC_PORT", "8795"))
    server = make_server(host, port, data_dir, token)
    print(f"meterly-sync listening on {host}:{port}, data in {data_dir}", file=sys.stderr)
    server.serve_forever()


if __name__ == "__main__":
    main()
