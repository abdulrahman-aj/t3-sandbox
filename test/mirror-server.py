import functools
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import sys


class QuietHandler(SimpleHTTPRequestHandler):
    def log_message(self, format, *args):
        pass


handler = functools.partial(QuietHandler, directory=sys.argv[1])
with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
    print(f"port {server.server_port}", flush=True)
    server.serve_forever()
