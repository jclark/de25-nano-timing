"""Web front end. The same interface is there for other programs as JSON:

GET /api/state           Session.state() with guide.describe() under "guide"
GET /api/layout          the board's pins and parts
GET /api/file            the finished calibration
POST /api/COMMAND        Session.submit(), with the argument as JSON body
"""

import json
import os
import socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from . import guide, layout
from .session import COMMANDS

STATIC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "static")
TYPES = {".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8",
         ".css": "text/css; charset=utf-8", ".svg": "image/svg+xml"}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    session = None

    def log_message(self, *args):
        pass

    def reply(self, status, body, ctype="application/json", extra=()):
        if not isinstance(body, bytes):
            body = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        for k, v in extra:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = self.path.partition("?")[0]
        if path == "/api/state":
            state = self.session.state()
            state["guide"] = guide.describe(state)
            return self.reply(200, state)
        if path == "/api/layout":
            return self.reply(200, layout.export(self.session.board.source))
        if path == "/api/file":
            with self.session.lock:
                text, info = self.session.text, self.session.file
            if text is None:
                return self.reply(404, {"error": "No calibration yet."})
            return self.reply(200, text.encode(), "text/plain; charset=utf-8",
                              [("Content-Disposition",
                                'attachment; filename="%s"' % info["name"])])
        name = "index.html" if path == "/" else path[1:]
        if name not in os.listdir(STATIC):
            return self.reply(404, {"error": "Not found."})
        with open(os.path.join(STATIC, name), "rb") as f:
            self.reply(200, f.read(), TYPES.get(os.path.splitext(name)[1],
                                                "application/octet-stream"))

    def do_POST(self):
        # A page from another site cannot send this type without asking first.
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(min(length, 4096))
        name = self.path.removeprefix("/api/")
        if self.headers.get_content_type() != "application/json" or name not in COMMANDS:
            return self.reply(400, {"error": "Bad request."})
        try:
            arg = json.loads(body or b"null")
        except ValueError:
            return self.reply(400, {"error": "Bad request."})
        error = self.session.submit(name, arg)
        self.reply(409 if error else 200, {"error": error})


def addresses(bind, port):
    if bind not in ("0.0.0.0", ""):
        return ["http://%s:%d/" % (bind, port)]
    out = ["http://%s:%d/" % (socket.gethostname(), port)]
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("192.0.2.1", 9))     # sends nothing, only picks a route
            out.append("http://%s:%d/" % (s.getsockname()[0], port))
    except OSError:
        pass
    return out


def serve(session, bind, port):
    """Run the front end until interrupted."""
    Handler.session = session
    server = ThreadingHTTPServer((bind, port), Handler)
    server.daemon_threads = True
    print("Skew calibration%s. Open one of these in a browser:" %
          (" (dry run, simulated board)" if session.board.dry_run else ""))
    for url in addresses(bind, port):
        print("  " + url)
    print("Press Ctrl-C to stop.", flush=True)
    try:
        server.serve_forever()
    finally:
        server.server_close()
