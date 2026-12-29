#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
fixtures=$(mktemp -d /tmp/haru-editor.XXXXXX)
trap 'rm -rf "$fixtures"' EXIT
(
  cd "$fixtures"
  curl -fsSL https://spec.commonmark.org/0.31.2/spec.json -o spec.json
  echo "d431b29d97b6f73e69d547109cf5081578fac931e72afe95639ebe766c1b2a20  spec.json" | shasum -a 256 -c -
  ffmpeg -loglevel error -f lavfi -i 'sine=frequency=440:duration=5' tone.wav
  ffmpeg -loglevel error -f lavfi -i 'testsrc2=size=320x180:duration=6:rate=24' -c:v libx264 -pix_fmt yuv420p bars.mp4
)
HARU_EDITOR_FIXTURES="$fixtures" HARU_EDITOR_ONLY=1 ./scripts/check-task-workflows.sh
