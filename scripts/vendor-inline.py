"""Reproduce the checked-in browser assets without executing npm scripts."""
from pathlib import Path
import base64, hashlib, tarfile, urllib.request

root = Path(__file__).resolve().parents[1]
cache = root / "build/inline-vendor"
out = root / "apple/InlineRender"
cache.mkdir(parents=True, exist_ok=True)
out.mkdir(exist_ok=True)
packages = [
    ("mermaid", "13.0.0",
     "0Uk8PJOpT+swi1Pl+tuja0rpeBFNpC8KXNQwFqyBvggxR3ywmM6fA4JJDSJCTjFvPHSjlly7dsuedjHZR4GGIQ==",
     {"dist/mermaid.min.js": "mermaid.js", "LICENSE": "Mermaid-LICENSE.txt",
      "THIRD_PARTY_NOTICES": "Mermaid-NOTICES.txt"}),
    ("mathjax", "3.2.2",
     "Bt+SSVU8eBG27zChVewOicYs7Xsdt40qm4+UpHyX7k0/O9NliPc+x77k1/FEsPsjKPZGJvtRZM1vO+geW0OhGw==",
     {"es5/tex-svg-full.js": "mathjax.js", "LICENSE": "MathJax-LICENSE.txt"}),
]
for name, version, digest, files in packages:
    path = cache / f"{name}-{version}.tgz"
    if not path.exists():
        urllib.request.urlretrieve(f"https://registry.npmjs.org/{name}/-/{path.name}", path)
    if base64.b64encode(hashlib.sha512(path.read_bytes()).digest()).decode() != digest:
        raise SystemExit(f"Unexpected archive for {name}")
    with tarfile.open(path) as archive:
        for src, dest in files.items():
            (out / dest).write_bytes(archive.extractfile("package/" + src).read())
