#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ui="${1:-apple}/Packages"
flags=(-O)
if (( $# )) && ! grep -q ListContentViewport "$ui/HaruUI/ListViewport.swift"; then flags+=(-D BASELINE); fi
swiftc "${flags[@]}" "$ui/HaruUI/ListViewport.swift" "$ui/HaruSharedUI/HaruHover.swift" "$ui"/HaruSharedUI/InteractionContext.swift(N) tests/ux/ViewportBench.swift -o "$work/viewport"
"$work/viewport"
