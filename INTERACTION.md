# macOS interaction contract

AppKit delivers events, runs control tracking loops, manages field editors and IME composition, and owns drag sessions, sheets, menus and accessibility. Use the responder chain for native controls. Haru policy applies to custom surfaces and workspace commands.

## Window and presentation ownership

Each window owns one main-actor `InteractionContext`. Its AppKit view hierarchy supplies the scope tree. Split panes, toolbars, sidebars and inspectors are ordinary siblings. A blocking presentation restricts new interaction to its root and descendants. A spatial `HoverBarrier` only occludes the covered area. Keep domain decisions in the feature.

* Use `NativeModalHost` for window-wide custom content. Supply its existing body and backdrop. Keep native sheets for system dialogs and confirmations where applicable. A panel with its own window also needs a token in its parent.
* Acquire a fresh token with `begin` before adding the view. Call `didPresent` once mounted. Call `beginDismissal` before fading, remove the view, then call `didDismiss` with that exact token. A superseded callback cannot release a newer presentation. Teardown may repeat.
* Check the capability for the receiving view. A drop destination, a new drag source, a keyboard command and a hover target have different eligibility. AppKit menu and popover tracking suspends competing workspace input. Use the peer token returned by the transient coordinator when closing a selector.
* AppKit text commands retain priority during composition. Workspace cancellation runs once per eligible event. Keep the top scope through asynchronous dismissal and ignore repeating Escape. Preserve native editing shortcuts. Do not add timing guards.
* Keep previous focus weak. Reusable views conform to `InteractionIdentity`. Restore only a visible, attached, enabled responder that still represents the same object in the intended window. A modal exposes only the active subtree to accessibility. Supply independent control names, values and actions.

## Pointer and visual state

* Register a mounted surface with `WindowPointerRouter` and detach it when leaving its window. Use the existing compatibility monitor for unmanaged windows. Managed windows observe dispatch through `HaruPointerWindow`.
* Resolve only mounted candidates. A table index identifies a candidate. Validate clipping, the painted row shape and the part geometry before applying hover or activation. Keep insertion slots separate. Call `geometryChanged(in:)` after reuse or relevant layout changes. Coalesce work and repaint only changed controls.
* Call `capture` with a weak cancellation closure on press. Release it on mouse-up, detachment and identity change. Revalidate the part at release. Invalidate pending native drag initiation on reuse. AppKit owns the drag session, previews and settling.
* Clear transient state on incompatible presentation changes, window resignation, scrolling and drag initiation. Resolve again after scrolling settles or deliberate movement resumes. Keep selection, navigation, expansion and anchored presentation state independent.
* Derive cursor rectangles or updates from the action currently available, including selection mode and modifiers. Respect native text controls. Avoid cursor stacks driven by enter and exit callbacks.
* Help is opt-in. Use it for clipped text, expanded values, unavailable reasons, ambiguous actions and useful shortcuts. Only one registered host is eligible per window. Check eligibility at request and timer delivery. Preserve bubble hover and Escape dismissal. Activation suppresses immediate reopening until exit or a different trigger. Keep the managed renderer until native help tags pass the same isolation, timing and recycling tests.

## Verification

Run `scripts/check-interaction.py` for working-tree changes or pass a base revision for branch changes. Review new monitors, cursor stacks, raw help, duplicate hosts and Escape interception. Native exceptions belong in the integration layer and need a documented purpose.

With local Swift bindings and the release FFI archive built, run `scripts/check-native-interaction.sh` in a macOS login session. It uses a temporary library. See [hover verification](docs/product/HOVER.md) for the optimized fixtures. Compare p50, p95 and p99 on the same machine. Test real hardware scrolling, native menu tracking, IME, VoiceOver, drag settlement and interrupted animations before release.
