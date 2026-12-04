from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    starting = True

    def do_GET(self):
        if self.path == "/starting" and Handler.starting:
            Handler.starting = False
            self.send_response(502)
        elif self.path == "/unavailable":
            self.send_response(502)
        else:
            self.send_response(200)
        self.end_headers()


with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    print(f"port {server.server_port}", flush=True)
    server.serve_forever()
