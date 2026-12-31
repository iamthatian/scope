"""Run a real LinkPresentation and WebKit round trip on loopback."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import argparse
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import tempfile
import threading
import zlib


def chunk(kind, payload):
    return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload))


# A textured thumbnail avoids the system preview filter for single-color spacers.
pixels = b"".join(b"\0" + bytes((x + y) % 256 for x in range(640 * 3)) for y in range(360))
image = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 640, 360, 8, 2, 0, 0, 0))
         + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b""))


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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("benchmark", type=Path)
    parser.add_argument("--live", action="store_true", help="Also load a public GitHub PR and a muted YouTube video")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp, ThreadingHTTPServer(("127.0.0.1", 0), Preview) as server:
        # Give WebKit the same bundle identity mechanism as a normal app.
        contents = Path(tmp) / "HaruEditorTest.app" / "Contents"
        executable = contents / "MacOS" / "testEditor"
        executable.parent.mkdir(parents=True)
        shutil.copy2(args.benchmark, executable)
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "dev.ianpark.haru-editor-test",
            "CFBundleExecutable": executable.name,
            "CFBundlePackageType": "APPL",
        }))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        targets = ["pdf", f"http://127.0.0.1:{server.server_port}/"]
        if args.live:
            targets.extend(["https://github.com/apple/swift-collections/pull/923",
                            "https://youtu.be/jNQXAC9IVRw"])
        failed = []
        try:
            for target in targets:
                result = subprocess.run([executable, "--embed-audit", target], timeout=75)
                if result.returncode:
                    failed.append(target)
        finally:
            server.shutdown()
        if failed:
            raise SystemExit("Failed embeds: " + ", ".join(failed))


if __name__ == "__main__":
    main()
