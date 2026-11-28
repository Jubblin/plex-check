#!/usr/bin/env python3
"""Minimal fake Plex for smoke tests. Switch behaviour with GET /__mode/<ok|missing|empty>."""
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import urlparse, parse_qs

TOKEN, MODE, TOTAL = "good", {"v": "ok"}, 50
LIBS = [("1", "movie", "Movies"), ("2", "show", "TV"), ("3", "photo", "Photos")]

def item_rk(lib, n): return 100 * int(lib) + n + 1  # rk 101.. for Movies, 201.. for TV

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def send(self, code, body=b"", ctype="application/json", extra=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def j(self, obj): self.send(200, json.dumps({"MediaContainer": obj}).encode())

    def do_GET(self):
        u = urlparse(self.path); q = parse_qs(u.query); p = u.path
        if p.startswith("/__mode/"):
            MODE["v"] = p.split("/")[2]; return self.send(200, b"ok")
        if p == "/identity": return self.j({"machineIdentifier": "mock"})
        if self.headers.get("X-Plex-Token") != TOKEN: return self.send(401)
        if p == "/library/sections":
            return self.j({"Directory": [{"key": k, "type": t, "title": n} for k, t, n in LIBS]})
        if p == "/activities": return self.j({"Activity": []})
        parts = p.strip("/").split("/")
        if parts[:2] == ["library", "sections"] and len(parts) == 4 and parts[3] == "all":
            lib = parts[2]
            if MODE["v"] == "empty" and lib == "2": return self.j({"totalSize": 0, "size": 0})
            if "file" in q:
                m = [str(r) for r in (item_rk(l, n) for l, _, _ in LIBS for n in range(TOTAL))
                     if "/data/%d.mkv" % r == q["file"][0]]
                return self.j({"size": len(m), "Metadata": [{"ratingKey": m[0]}] if m else []})
            start = int(q.get("X-Plex-Container-Start", ["0"])[0])
            return self.j({"totalSize": TOTAL, "size": 1, "Metadata": [{"ratingKey": str(item_rk(lib, start))}]})
        if parts[:2] == ["library", "metadata"]:
            rk = int(parts[2])
            part = {"key": "/library/parts/%d/file.mkv" % rk, "file": "/data/%d.mkv" % rk,
                    "exists": not (MODE["v"] == "missing" and rk // 100 == 2), "accessible": True}
            return self.j({"Metadata": [{"ratingKey": str(rk), "Media": [{"Part": [part]}]}]})
        if parts[:2] == ["library", "parts"]: return self.send(206, b"x" * 1024, "video/x-matroska")
        self.send(404)

HTTPServer(("127.0.0.1", int(sys.argv[1]) if len(sys.argv) > 1 else 32499), H).serve_forever()
