#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ui="${1:-apple}/Packages/HaruSharedUI"
# Compile just the production session and resolver without app storage or UI previews.
sed '/^\/\/ MARK: - Standardized Visual Primitives/,$d' "$ui/DragAndDrop.swift" > "$work/Session.swift"
sed '/MARK: - Faithful Drag Previews/,$d' "$ui/TaskDragSupport.swift" > "$work/Resolver.swift"
echo '#endif' >> "$work/Resolver.swift"
flags=(-O -D TASKS)
if (( $# )) && ! grep -q previousProposal "$work/Resolver.swift"; then flags+=(-D BASELINE); fi
if ! grep -q TaskHierarchyIndex "$work/Resolver.swift"; then flags+=(-D LEGACY_LIST); fi
swiftc "${flags[@]}" "$ui/HaruHover.swift" "$work"/{Session,Resolver}.swift tests/ux/DropBench.swift -o "$work/drop"
"$work/drop"
