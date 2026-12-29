#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ui="${1:-apple}/Packages/HaruSharedUI"
{
  echo 'import SwiftUI'
  echo 'import ImageIO'
  sed -n '/^final class ImagePreview:/,/^}/p' "$ui/Attachments.swift"
  sed -n '/^@MainActor final class GalleryThumbnails:/,/^}/p' "$ui/AttachmentBrowser.swift"
} > "$work/Gallery.swift"
flags=(-O)
if (( $# )) && ! grep -q inFlight "$work/Gallery.swift"; then flags+=(-D BASELINE); fi
swiftc "${flags[@]}" "$work/Gallery.swift" tests/ux/GalleryBench.swift -o "$work/gallery"
"$work/gallery"
