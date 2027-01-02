#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
root="${1:-apple}"
packages="$root/Packages"
apps="$root/Apps"
# Compile just the production session and resolver without app storage or UI previews.
sed '/^\/\/ MARK: - Standardized Visual Primitives/,$d' "$packages/HaruInteraction/DragDrop/DragAndDrop.swift" > "$work/Session.swift"
sed '/MARK: - Faithful Drag Previews/,$d' "$apps/Tasks/Features/Board/TaskDragSupport.swift" > "$work/Resolver.swift"
echo '#endif' >> "$work/Resolver.swift"
flags=(-O -D TASKS)
if grep -q haruMaxTaskDepth "$work/Resolver.swift"; then
  flags+=(-I build/bindings -Xcc -fmodule-map-file=build/bindings/haru_ffiFFI.modulemap
    build/bindings/haru_ffi.swift target/release/libharu_ffi.a -lsqlite3)
fi
if (( $# )) && ! grep -q previousProposal "$work/Resolver.swift"; then flags+=(-D BASELINE); fi
if ! grep -q TaskHierarchyIndex "$work/Resolver.swift"; then flags+=(-D LEGACY_LIST); fi
swiftc "${flags[@]}" "$packages/HaruInteraction/Pointer/HaruHover.swift" "$packages/HaruInteraction/Ownership/InteractionContext.swift"(N) "$work"/{Session,Resolver}.swift tests/ux/DropBench.swift -o "$work/drop"
"$work/drop"
