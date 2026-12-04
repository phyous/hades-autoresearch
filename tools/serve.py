#!/usr/bin/env python3
"""Tiny static server with HTTP Range support (mp4 seeking/Safari). usage: serve.py DIR PORT"""
import http.server, os, re, sys

ROOT, PORT = os.path.abspath(sys.argv[1]), int(sys.argv[2])

class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k): super().__init__(*a, directory=ROOT, **k)
    def send_head(self):
        path = self.translate_path(self.path)
        rng = self.headers.get("Range")
        if not rng or not os.path.isfile(path):
            self._remaining = None
            return super().send_head()
        m = re.match(r"bytes=(\d*)-(\d*)", rng)
        size = os.path.getsize(path)
        start = int(m.group(1)) if m.group(1) else 0
        end = min(int(m.group(2)) if m.group(2) else size - 1, size - 1)
        f = open(path, "rb"); f.seek(start)
        self.send_response(206)
        self.send_header("Content-Type", self.guess_type(path))
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.send_header("Content-Length", str(end - start + 1))
        self.end_headers()
        self._remaining = end - start + 1
        return f
    def copyfile(self, src, dst):
        rem = getattr(self, "_remaining", None)
        if rem is None: return super().copyfile(src, dst)
        while rem > 0:
            buf = src.read(min(1 << 20, rem))
            if not buf: break
            dst.write(buf); rem -= len(buf)

http.server.ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
