"""Run a real LinkPresentation and WebKit round trip on loopback."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import struct
import subprocess
import sys
import threading
import zlib


def chunk(kind, payload):
    return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload))


image = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 640, 360, 8, 2, 0, 0, 0))
         + chunk(b"IDAT", zlib.compress((b"\0" + b"\x27\x56\x99" * 640) * 360)) + chunk(b"IEND", b""))


class Preview(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/card.png":
            data, mime = image, "image/png"
        elif self.path == "/":
            data = f"""<!doctype html><html><head>
              <title>Local reader</title><meta property="og:title" content="Haru OG test">
              <meta property="og:image" content="http://127.0.0.1:{self.server.server_port}/card.png">
              </head><body><h1>Local reader</h1></body></html>""".encode()
            mime = "text/html"
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


with ThreadingHTTPServer(("127.0.0.1", 0), Preview) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    result = subprocess.run([sys.argv[1], "--embed-audit", f"http://127.0.0.1:{server.server_port}/"])
    server.shutdown()
    sys.exit(result.returncode)
