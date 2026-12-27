# Haru release checks

Run from the checkout on an Apple Silicon Mac with Xcode, the iOS Simulator runtime, Python 3, Node and Rust stable. Run `rustup target add aarch64-apple-ios aarch64-apple-ios-sim` and `cargo fetch --locked` once. The build scripts use locked dependencies offline. Use a separate checkout for simultaneous builds that change Cargo targets or SDK environments.

## Pinned candidate verification

Start in a clean checkout. Run `scripts/check.sh` before building in Xcode. Avoid running other Cargo or Swift builds in the same directory during verification because the app and command-line tools share generated files. Run `scripts/check-public-imports.sh` for the opt-in sample archive checks. Use `scripts/bench.sh` with idle hardware for Mac timings.

Choose **Verify Candidate** on **My Mac** in the workspace. This builds the three Mac test apps and runs the physical pair, a fresh simulator and six local distribution exports. The phone needs to be connected, trusted and unlocked. The workflow installs signed development builds over the three iPhone apps without uninstalling them. The tests select isolated libraries. Live sync runs only in UUID-scoped private development zones. The distribution stage uses Xcode automatic provisioning and exports to disk. It never requests schema deployment or upload. Results are in `build/release/exports.log`. A populated public sample cache enables the simulator media checks.

Check the following results against the same revision.

- `build/release/candidate.log` records the Git revision and status of each stage. Inspect failures even if Xcode reports a successful build.
- `build/paired/<run-id>/run.log` records each transfer, return edit, relaunch and fixture cleanup. The run ID comes from `build/paired/latest`. Each phone editor writes its own report. Check for `SKIP`, `UNCONFIRMED` and `OVER TARGET` separately. The phone does not request notification permission during these tests. `scripts/check-reminders.sh` verifies the Tasks adapter with native triggers and a simulated delivery service.
- `build/release/acceptance.log` covers the disposable simulator. Marked-text and accessibility-tree checks cannot establish what a real keyboard or VoiceOver user experiences.
- `build/release/selected-archives` points to the last successful local archive set. Verify its path against this run before using it. The distribution ZIP contains a SHA-256 manifest. A local export does not certify App Store acceptance.

## Repeatable checks

For the opt-in public import check, run `scripts/check-public-imports.sh` with GitHub CLI available. The runner verifies the pinned data blobs in `tests/platform/public-imports.tsv`, imports into temporary stores, then reopens each store and compares it with its source. It never loads vault plugins. Keep third-party content out of the repository.

The runner caches verified blobs in `build/public-samples/samples`. With those samples available, run the encrypted Rust round trips with `HARU_MEDIA_FIXTURES="$PWD/build/public-samples/samples" cargo test --locked -p haru-storage --test media_exports -- --include-ignored`. Run `HARU_MEDIA_ONLY=1 scripts/simulator-acceptance.sh` for the focused Notes and Journal checks on a disposable simulator. Use `HARU_MEDIA_TESTS=1` to include the same fixtures in the full acceptance run. The simulator checks attachment hashes after reopening each store.

The cases include Joplin ENEX fixtures, Obsidian Markdown, converted Apple Notes Markdown, Apple Journal HTML and Day One JSON. The Diarium case uses a public sidecar and synthetic JSON based on the [community format example](https://forum.diariumapp.com/d/3519-how-format-for-exported-files-will-look-like). The two Markdown sources and the Diarium example cannot establish native Apple Notes or full Diarium export fidelity. Incomplete upstream examples have separate failure checks. Only the temporary test copies omit missing media references or entries that require missing files.

| Command or scheme | Evidence |
| --- | --- |
| `cargo clippy --workspace --all-targets --locked --offline -- -D warnings` | Rust diagnostics |
| `scripts/check.sh` | Workspace tests, native app builds, plain and encrypted replica retries, Mac editor, isolation, restore, exports and privacy |
| `scripts/check-automation.sh` and `node tests/platform/clip.mjs` | CLI, MCP, Swift owner bridge, browser capture |
| `python3 tests/platform/release.py` | Simulated distribution files, certificate and entitlement failures, tampered package rejection, preservation of the last verified ZIP |
| `scripts/check-phone-link.sh` and `scripts/check-share.sh` | Device and simulator links, embedded extension bundle IDs |
| `scripts/simulator-replica.sh` or build **Simulator Replicas** on My Mac | Mac and a newly created iOS simulator exchange encrypted records, edit offline, reopen and verify text, media, retries, privacy and account fences. Xcode writes `build/simulator-replica.log`. The script disposes of its own simulator. |
| `scripts/simulator-acceptance.sh` or build **Simulator Acceptance** on My Mac | Builds all three Debug apps using Xcode, creates a new iPhone 17 simulator, runs the checks below, then removes only that simulator. Check `build/release/acceptance.log` for `PASS simulator acceptance`. |
| **Benchmark Notes**, **Benchmark Tasks**, **Benchmark Journal** | Run each on an iOS simulator. Wait for 40 imports and the mounted editor verdict. These schemes use a temporary library. |
| `HARU_BENCH_COUNT=2500 scripts/bench.sh` | Optimized offscreen Mac benchmarks. Check every p95 line against the budget. |
| **Verify Haru** on My Mac | Signed development builds, entitlements, Vision and Keychain. Check the current run of `build/cloud/verification.log`. |
| **Live Haru** on My Mac | Signed development iCloud tests with temporary zones. Check the current run of `build/live-cloud.log` for all three round trips and cleanup. |

The simulator replica fixture uses real Rust/Loro stores and CloudKit record conversion with a test key exchange. The live Mac test uses Apple's private development database. Validate actual iCloud Keychain propagation separately using a signed-in test account on two devices. Keep personal libraries out of test runs.

## Isolated simulator coverage

Each run exercises 250 synthetic records and 40 imports per app. The runner fails when a p95 budget is exceeded. UIKit mounts the editor at the largest Dynamic Type size with RTL layout and increased contrast, commits mixed-script marked text, revisits an emoji selection, links another record and verifies undo. Each app tests a synchronizable Keychain lookup between two independent library keys on the same simulator. The simulator has no signed-in iCloud account.

Tasks uses a disposable EventKit calendar for duplicate detection, task and event edits, conflict resolution, deadline preservation, undo and unlink. The GitHub transport replays local responses with a synthetic token and exercises Keychain storage, authentication errors and removal. Notes and Journal import local fixtures for ENEX, Obsidian, Apple Notes, Apple Journal, Day One and Diarium. Keep the separate interactive checks for real keyboards, VoiceOver, private repository access and vendor-export fidelity.

## Physical Mac and iPhone verification

Connect and unlock one paired iPhone signed in to the same Apple Account as the Mac. Keep iCloud Keychain enabled on both. Save any in-progress edits before starting. Use **Paired Haru** on **My Mac** in the Xcode workspace and choose Product → Build. The scheme installs development builds over the three iPhone apps and restarts their processes. It never uninstalls them. Avoid concurrent installs or changing the code during the run.

The Mac uses the LiveTest configuration. The iPhone uses Debug and switches to a disposable library only when launched with the test environment. For each private development container the runner creates a unique `HaruTest-<UUID>` zone, sends multilingual text and an attachment larger than the inline limit, checks ciphertext on the server, receives the record on the phone, sends an edit back and trashes the item on the Mac. After a fresh launch the phone must observe the edit and the trash state. The test passes a run ID and phase to the phone. No library keys or record payloads travel through the test runner.

Read the run ID from `build/paired/latest` and inspect `build/paired/<run-id>/run.log`. Look for a per-app PASS, three zone removals, three iPhone purge receipts and `PASS paired suite and cleanup`. A successful build banner alone is insufficient. If a run was interrupted, retain the ID and verify cleanup before retrying. This test exercises explicit sync and process restart. Background delivery, a physical keyboard and VoiceOver need separate checks.

## Live private repository verification

Run `scripts/check-private-github.sh OWNER/REPOSITORY ISSUE_NUMBER PULL_NUMBER` using a signed-in GitHub CLI with read access. The script first checks private visibility, then tests the app's endpoint construction and response decoding via GitHub CLI. It separately runs the Swift network client with no token, the existing credential supplied by pipe, and an invalid token. Only the direct client checks qualify for the app's authenticated networking gate. The test makes no repository edits or credential changes.

## Local signing and distribution

Use the shared schemes in `apple/Haru.xcworkspace` with **My Mac** as the destination. Use Product → Build. These schemes use post-actions. Check the log timestamp and final PASS line even if Xcode shows a successful build.

1. Run `python3 scripts/check-release.py`. Each extension may only access its own capture inbox. Journal's database stays private. Mac migration access is limited to a read-only exception for each app's own legacy directory.
2. Run `scripts/archive.sh --unsigned` for a structural dry run. **Local Release** or `scripts/archive.sh` creates six signed Release archives under a new `build/archives/run.*` directory. Look for `PASS six signed archives` in `build/release/signing.log` when building from Xcode. The selected directory is written to `build/release/selected-archives` only after a successful signed run. Check this selection before exporting.
3. **Distribution Export** runs `scripts/distribution-export.sh` for the selected archives. Xcode may create or refresh signing certificates and provisioning profiles with automatic signing. The export destination is always disk. Version management and symbol uploads are disabled. The script rechecks the archives, verifies installer signatures, extracts each package and checks signed app and extension entitlements. It verifies production push, production CloudKit, the distribution team, identifiers and matching host and extension versions. Check `build/release/exports.log` for `PASS six local distribution packages`. To use only existing signing materials, `scripts/archive.sh --local-export` runs archive and export without provisioning updates.
4. The run directory contains `Haru-distribution.zip` with three Mac App Store packages, three iOS App Store packages and `SHA256SUMS`. To rebuild the ZIP from verified packages, run `python3 scripts/check-release.py --collect "$(cat build/release/selected-archives)"`. It refuses changed packages. Use development builds for direct installation.

## Deferred production steps

Local exports do not validate the App Store Connect listing, deploy a schema or submit to TestFlight. Keep those operations separate from local signing.

1. Before any future deployment, review the CloudKit diff for each of `iCloud.dev.ianpark.haru-notes`, `iCloud.dev.ianpark.haru-tasks` and `iCloud.dev.ianpark.haru-journal`. Verify the private zone type `UpdateBatch` and optional fields `payload` (Bytes) and `asset` (Asset). Review public database grants and indexes independently. Keep development fixture zones out of production.
2. Obtain release approval before deploying a schema or uploading a build. Check build numbers against App Store Connect and include the Mac migration justification for review. After distribution, use disposable records on a test account to test offline concurrent edits, airplane-mode restart, missing and restored keys, account changes, deletion, links and media on both platforms. Confirm pending writes are acknowledged after retries, large assets reopen and Journal bodies stay out of Notes, Tasks and the shared index.

## Interactive acceptance

- Use the Korean keyboard and mixed RTL text. Change apps during composition and during selection. Try Return, Tab, Shift-Tab, Delete, paste, link navigation, Undo and Redo.
- Enable VoiceOver, Reduce Motion and the largest Dynamic Type size. Check the calendar date, selection and busy state, graph list, focus order, editor commands and recovery prompts.
- Use a disposable writable calendar. Save a block, change the task and event independently, confirm conflict handling, then unlink. Verify cancellation, access denial and missing events leave tasks intact.
- Use a test repository with a read-only scoped credential. Verify private issue and pull request status, credential removal, revoked access, no automatic task completion and rule undo.
- Compare representative exports from each source app with imported counts, dates, hierarchy, ambiguous names, tags, non-ASCII text, media bytes and links. Keep the source exports until the comparison passes.
