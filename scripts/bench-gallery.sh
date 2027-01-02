#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
attachments="${1:-apple}/Packages/HaruComponents/Attachments"
{
  echo 'import SwiftUI'
  echo 'import ImageIO'
  sed -n '/^final class ImagePreview:/,/^}/p' "$attachments/Attachments.swift"
  sed -n '/^@MainActor final class GalleryThumbnails:/,/^}/p' "$attachments/AttachmentBrowser.swift"
} > "$work/Gallery.swift"
flags=(-O)
if (( $# )) && ! grep -q inFlight "$work/Gallery.swift"; then flags+=(-D BASELINE); fi
swiftc "${flags[@]}" "$work/Gallery.swift" tests/ux/GalleryBench.swift -o "$work/gallery"
"$work/gallery"
