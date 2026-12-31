"""Check ScreenCaptureKit output from CaptureVideo.swift with the testsrc2 fixture.

Run with the frame directory. The synthetic clip has six saturated vertical
bars. Track their height through line insertion and deletion. Do not accept
a capture with no edits, an empty player, or a one-frame dropout.
"""
import json
import sys
from pathlib import Path

from PIL import Image

root = Path(sys.argv[1])
audit = json.loads((root / "video.json").read_text())["scroll"][0]
if not audit["pass"]:
    sys.exit(f"Native playback failed {audit}")

# Sample inside the six bars of the 1250 x 760 Tasks fixture, excluding the
# player controls. Thresholds allow for JPEG and display color management.
bars = [(1, 0, 0), (0, 1, 0), (1, 1, 0), (0, 0, 1), (1, 0, 1), (0, 1, 1)]


def video_top(path):
    with Image.open(path) as image:
        w, h = image.size
        patch = image.crop((round(w * .24), 0, round(w * .696), h)).resize((60, 150))
    rows = []
    for y in range(12, 100):
        hits = 0
        for i, expected in enumerate(bars):
            pixel = patch.getpixel((5 + i * 10, y))
            bright = min(v for v, high in zip(pixel, expected) if high)
            dark = max(v for v, high in zip(pixel, expected) if not high)
            if bright - dark > 65:
                hits += 1
        if hits >= 4:
            rows.append(y)
    return rows[0] if len(rows) >= 50 else None


frames = sorted(root.glob("*.jpg"))
# WindowServer may send a final completely black surface after orderOut.
# Keep any black frame inside the stream, including a blank player in a live UI.
if frames:
    with Image.open(frames[-1]) as last:
        if max(hi for _, hi in last.getextrema()) < 3:
            print("Window closed at", frames.pop().name)
tops = [video_top(path) for path in frames]
if not any(tops):
    sys.exit("No visible color bars")
# Ignore loading and the initial scroll into position. Begin at the first
# complete view of the player in the typing position.
start = next((i for i, top in enumerate(tops) if top and 19 <= top <= 24), None)
if start is None or len(tops) - start < 24:
    sys.exit("Insufficient capture at the editing position")
drops = [i for i in range(start, len(tops)) if tops[i] is None]
if drops:
    sys.exit(f"Missing or obscured video at frames {drops}")
moves = [i for i in range(start + 1, len(tops)) if abs(tops[i] - tops[i - 1]) >= 4]
print(f"{len(tops) - start} complete player frames from {start}, no dropouts, line moves {moves}")
if len(moves) != 8:
    sys.exit("Expected four newline and backspace cycles")
