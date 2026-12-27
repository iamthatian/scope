# Quick Capture

Use Quick Capture in the app menu or press Shift–Command–N. The editor opens with the current app selected. Write first, then choose where to save. Command–Return saves, and Shift–Command–Return starts another capture after saving. Close keeps unfinished work. Open Drafts to switch between unfinished and queued items or discard the current draft.

## Choosing a destination

- Notes and Tasks share a device-local Inbox for undecided thoughts. Open a draft in either app, choose a destination, then save.
- Choose another app and press Continue to hand the draft to that app for review. Only the capture action is in the URL. The receiving app stages a local copy before removing the transfer. If the app is closed or locked, reopen Quick Capture there after unlocking.
- Journal has its own private Inbox. Journal drafts cannot be sent through the general Inbox. Text composed in Notes or Tasks and explicitly sent to Journal remains in the shared handoff store until received. Start in Journal when the original text must stay private from the first keystroke.
- Details offers a title where applicable, a source link and an existing item to append to or prepend to. If an existing item changes, reselect the destination after reviewing the change.

## Working with content

In Tasks, try “내일 전화 !1” or “Review tomorrow !high”. Inspect the recognized details and opt in to apply them. To keep the original wording, leave the toggle off. Use One task per line for a list of up to 500 tasks. Batch mode keeps lines as titles and does not apply the single-task parser.

In Journal, the moment preset prepends a time to the draft and targets the most recently modified entry dated today, if one exists. Choose a new entry in Details to keep it separate.

Attach files using the paperclip. Use the attachment menu to extract text from supported images and PDFs. Recording and transcription require system permissions and device support. On iOS, the camera and drawing menu supports document scans and sketches.

## Other entry points

- On Mac, enable a menu bar shortcut or the per-app Control–Option–Command shortcut with N, T or J. The global shortcut requires the corresponding app to be running. Selected text is available through Services.
- Add a Quick Capture widget or control on supported systems. The widget displays no document content. Open Quick Capture and Save a capture draft are also available as App Intents.
- Share text, a web link, images, PDFs or audio to one app. The extension stages an encrypted payload in its own app group. Open Quick Capture in the receiving app to review it. Text is limited to 1 MiB and files to 32 MiB total.
- The typed automation commands are capturePlan and quickAdd. Use one stable requestID UUID for each logical save. Reuse it only when retrying the same payload. Optional parseZone enables task parsing using an IANA time zone. For an append, provide id and revision. Draft queues are internal to the native clients.

## Storage and verification

Unfinished drafts, transfers, and save receipts stay local. A committed item enters the destination’s ordinary Loro and sync path. Receipts and document writes commit together. Preserve a draft on a save error and retry it before changing its content.

Run scripts/check-capture.sh for Rust and Swift bridge tests with disposable stores. Run scripts/check-share.sh for unsigned host and extension packaging. Signed tests must separately exercise the keychain groups, Journal lock, App Intents, widgets, share sheet, process termination and offline handoffs on both platforms.
