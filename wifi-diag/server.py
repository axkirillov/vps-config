#!/usr/bin/env python3
"""Tiny receiver for WiFi diagnostic submissions (static site /wifi/ form + script)."""

import os
import re
import sys
import time
import json
import secrets
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

STATE_DIR = os.environ.get("WIFI_DIAG_DIR", "/var/lib/wifi-diag")
OUT_DIR = os.path.join(STATE_DIR, "uploads")
MAX_BYTES = 8 * 1024 * 1024
HOST = os.environ.get("WIFI_DIAG_HOST", "127.0.0.1")
PORT = int(os.environ.get("WIFI_DIAG_PORT", "3003"))


def safe_name(raw: str, default: str) -> str:
    name = os.path.basename(raw or "").strip()
    name = re.sub(r"[^A-Za-z0-9._-]", "_", name)
    name = name.lstrip(".") or default
    return name[:100]


def save_bytes(name: str, data: bytes) -> str:
    os.makedirs(OUT_DIR, exist_ok=True)
    stamp = time.strftime("%Y%m%d-%H%M%S")
    base, ext = os.path.splitext(name)
    candidate = f"{stamp}-{base}{ext}"
    n = 1
    while os.path.exists(os.path.join(OUT_DIR, candidate)):
        n += 1
        candidate = f"{stamp}-{base}-{n}{ext}"
    with open(os.path.join(OUT_DIR, candidate), "wb") as fh:
        fh.write(data)
    return candidate


class Handler(BaseHTTPRequestHandler):
    server_version = "wifi-diag/1.0"

    def log_message(self, fmt, *args):
        sys.stderr.write("%s %s\n" % (time.strftime("%Y-%m-%d %H:%M:%S"), fmt % args))

    def _reply(self, code: int, body: bytes, ctype: str = "text/plain; charset=utf-8"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        parsed = urlparse(self.path)
        path = parsed.path
        if path == "/ping":
            self._reply(200, b"pong")
            return
        if path in ("/setup", "/setup.ps1"):
            token_file = os.path.join(STATE_DIR, "setup-token")
            script_file = os.path.join(STATE_DIR, "setup.ps1")
            supplied = parse_qs(parsed.query).get("token", [""])[0]
            try:
                expected = open(token_file, "r", encoding="utf-8").read().strip()
                script = open(script_file, "rb").read()
            except OSError:
                self._reply(404, b"not found")
                return
            if expected and secrets.compare_digest(supplied, expected):
                self._reply(200, script)
            else:
                self._reply(403, b"forbidden")
            return
        self._reply(404, b"not found")

    def do_POST(self):
        parsed = urlparse(self.path)
        if parsed.path not in ("/submit", "/"):
            self._reply(404, b"not found")
            return

        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            length = 0
        if length <= 0:
            self._reply(400, b"empty body")
            return
        if length > MAX_BYTES:
            self._reply(413, b"payload too large")
            return

        data = self.rfile.read(length)
        if len(data) != length:
            self._reply(400, b"short read")
            return

        ctype = (self.headers.get("Content-Type") or "").lower()
        name = safe_name(parse_qs(parsed.query).get("name", [""])[0], "submission.txt")

        if "application/x-www-form-urlencoded" in ctype:
            fields = parse_qs(data.decode("utf-8", "replace"))
            text = fields.get("text", [""])[0]
            data = text.encode("utf-8")
            if name == "submission.txt":
                name = "form.txt"
        elif "application/json" in ctype:
            try:
                payload = json.loads(data.decode("utf-8", "replace"))
            except Exception:
                self._reply(400, b"invalid json")
                return
            if isinstance(payload, dict):
                text = payload.get("text") or payload.get("output") or ""
                data = str(text).encode("utf-8")
                if payload.get("name"):
                    name = safe_name(str(payload["name"]), "submission.txt")

        if not data.strip():
            self._reply(400, b"empty submission")
            return

        saved = save_bytes(name, data)
        self.log_message("saved %s (%d bytes)", saved, len(data))
        self._reply(200, saved.encode("utf-8"))


def main():
    os.makedirs(OUT_DIR, exist_ok=True)
    httpd = ThreadingHTTPServer((HOST, PORT), Handler)
    sys.stderr.write("wifi-diag listening on %s:%d, saving to %s\n" % (HOST, PORT, OUT_DIR))
    sys.stderr.flush()
    httpd.serve_forever()


if __name__ == "__main__":
    main()
