#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
src=${1:-apple}
{
  echo 'import AppKit'
  sed -n '/^  enum MenuCorridor {/,/^  }/p' apple/Packages/HaruComponents/Controls/HaruSelectionViews.swift
  echo 'struct Destination { let containerID: String; let anchorID: UUID }'
  echo 'enum Proposal { case none, insertionGap(String, Int, Int, Int), taskDestination(Destination) }'
  echo 'struct DragSessionCoordinator { static let shared = Self(); let proposal = Proposal.none }'
  cat tests/ux/InteractionStability.swift
  echo 'extension TableFixture {'
  sed -n '/^    private struct Anchor {/,/^    private func insertTasks(/{ /private func insertTasks(/!p; }' "$src/Apps/Tasks/Views/List/TaskListTable.swift"
  echo '}'
} > "$work/Fixture.swift"
flags=(-O -parse-as-library)
if (( $# )) && ! grep -q 'func viewportAnchors' "$work/Fixture.swift"; then flags+=(-D BASELINE); fi
swiftc "${flags[@]}" "$work/Fixture.swift" -o "$work/check"
"$work/check"
