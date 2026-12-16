"""Local stand-in for files.l2sur.cl: ETag, Range, request log and injected failures.

usage: server.py ROOT PORTFILE [PORT]. ROOT/www is served, ROOT/requests.log gets "code path".
ROOT/faults holds "substring mode" lines: 404 | cut (half the body) | corrupt (changed bytes) | slow |
moved (302 to /moved/<path>, which serves <path>).
"""
import hashlib
import http.server
import os
import sys
import time
import urllib.parse

root = sys.argv[1]


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        path = urllib.parse.unquote(self.path.split("?")[0]).lstrip("/")
        mode = None
        try:
            for line in open(root + "/faults"):
                text, wanted = line.rsplit(None, 1)
                if text in path:
                    mode = wanted
        except FileNotFoundError:
            pass
        if path.startswith("moved/"):
            path, mode = path[len("moved/"):], None
        elif mode == "moved":
            return self.reply(302, b"", path, extra={"Location": "/moved/" + path})
        file = os.path.join(root, "www", path)
        if mode == "404" or not os.path.isfile(file):
            return self.reply(404, b"", path)
        body = open(file, "rb").read()
        tag = '"%s"' % hashlib.md5(body).hexdigest()
        if self.headers.get("If-None-Match") == tag:
            return self.reply(304, b"", path, tag)
        if mode == "corrupt":
            body = bytes(b ^ 1 for b in body)
        code, extra, start = 200, {}, 0
        if self.headers.get("Range"):
            start = int(self.headers["Range"].split("=")[1].split("-")[0])
            if start >= len(body):
                return self.reply(416, b"", path)
            code, extra = 206, {"Content-Range": "bytes %d-%d/%d" % (start, len(body) - 1, len(body))}
        self.reply(code, body[start:], path, tag, extra, mode)

    def reply(self, code, body, path, tag=None, extra=None, mode=None):
        with open(root + "/requests.log", "a") as log:
            log.write("%d %s\n" % (code, path))
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        if tag:
            self.send_header("ETag", tag)
        for name, value in (extra or {}).items():
            self.send_header(name, value)
        self.end_headers()
        if mode == "slow":
            for i in range(0, len(body), 4096):
                self.wfile.write(body[i:i + 4096])
                self.wfile.flush()
                time.sleep(0.1)
            return
        self.wfile.write(body[:len(body) // 2] if mode == "cut" else body)
        if mode == "cut":
            self.close_connection = True

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[3]) if len(sys.argv) > 3 else 0), Handler)
with open(sys.argv[2] + ".tmp", "w") as f:
    f.write(str(server.server_port))
os.rename(sys.argv[2] + ".tmp", sys.argv[2])
server.serve_forever()
