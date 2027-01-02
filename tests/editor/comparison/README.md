# Editor command comparison

Run from the repository root on macOS with Xcode, the generated bindings and release FFI library required by [the surface suite](../../../scripts/check-editor-surfaces.zsh), and Node.js with npm. Tested with Node 26.13.0. Only this test directory uses the npm dependencies.

```sh
npm ci --prefix tests/editor/comparison --ignore-scripts --no-audit --no-fund
mkdir -p build/editor-phase
HARU_EDITOR_COMPARISON=1 zsh scripts/check-editor-surfaces.zsh > build/editor-phase/native.jsonl &&
  node tests/editor/comparison/compare.mjs build/editor-phase/native.jsonl
```

The environment variable selects a separate offscreen AppKit entry point for that command only. The standard suite remains available through `zsh scripts/check-editor-surfaces.zsh`. The fixture uses HARU_BENCH's private pasteboard. No app records or system clipboard contents are needed.

The default check fails on a missing case, unhandled expected key, or any change to either side of [the reviewed snapshots](baseline.json). Differences already recorded there are visible but allowed. Add `--strict` to the Node command to fail on every difference, including intentional policies. When fixing a case, inspect both results and update just the reviewed fields. A passing baseline check alone does not imply parity.

[Native.swift](Native.swift) creates a fresh ListTextView for each case. [compare.mjs](compare.mjs) creates a fresh Tiptap StarterKit editor and sends commands to its ProseMirror view in jsdom. The trailing-node extension is disabled to keep a synthetic terminal paragraph from affecting every comparison. Both P01 and P02 use ProseMirror pasteText because the input contains only plain text. Haru takes separate menu routes. A26 delivers one character at a time through input rules, then Backspace. A27 asserts the pinned keymap's refusal. No browser fallback is synthesized.

The reference projection converts list structure to visible prefixes, hard breaks to U+2028 and inter-block boundaries to LF. Positions are UTF-16. The field named caret is the selection's lower endpoint. Compare mark kinds and extents only. The test does not compare mark values, URL destinations, node IDs, selection direction, native pixels, physical key events, IME, disk or sync. It exercises Tiptap's configured ProseMirror stack, not a second independent bare ProseMirror editor.

L02-second presses Backspace twice from the start of Beta. L09-split selects `lp` in item 9 and presses Return, pushing the existing item 10 to 11. L09-undo and L09-redo replay the same edit in fresh editors so the restored range and final caret are checked separately. L05-nested repeats the split inside a bullet. L11 checks Shift-Return. Its follow-up cases load a list containing a soft break and exercise Return, Tab and Shift-Tab on the continuation line.

For A25 the native fixture also checks the exact URL and UTF-16 label, compatible formatting, paragraph boundaries and Undo/Redo outside the cross-editor comparison. Haru places the caret after the label, consistent with P05. Tiptap keeps the label selected.

See the [implementation plan and results](../../../docs/architecture/EDITOR_REFACTOR_PLAN.md) and [full audit](../../../docs/architecture/EDITOR_BEHAVIOR_AUDIT.md).
