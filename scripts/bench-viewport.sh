#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ui="${1:-apple}/Packages"
flags=(-O)
if (( $# )) && ! grep -q ListContentViewport "$ui/HaruRendering/Viewport/LibraryViewport.swift"; then flags+=(-D BASELINE); fi
swiftc "${flags[@]}" "$ui/HaruRendering/Viewport/LibraryViewport.swift" "$ui/HaruInteraction/Pointer/HaruHover.swift" "$ui/HaruInteraction/Ownership/InteractionContext.swift"(N) tests/ux/ViewportBench.swift -o "$work/viewport"
"$work/viewport"
