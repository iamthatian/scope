# Haru release checks

Run from the checkout on an Apple Silicon Mac with Xcode, the iOS Simulator runtime, Python 3, Node and Rust stable. Run `rustup target add aarch64-apple-ios aarch64-apple-ios-sim` and `cargo fetch --locked` once. The build scripts use locked dependencies offline. Use a separate checkout for simultaneous builds that change Cargo targets or SDK environments.

## Repeatable checks

| Command or scheme | Evidence |
| --- | --- |
| `cargo clippy --workspace --all-targets --locked --offline -- -D warnings` | Rust diagnostics |
| `scripts/check.sh` | Workspace tests, native app builds, plain and encrypted replica retries, Mac editor, isolation, restore, exports and privacy |
| `scripts/check-automation.sh` and `node tests/platform/clip.mjs` | CLI, MCP, Swift owner bridge, browser capture |
| `scripts/check-phone-link.sh` and `scripts/check-share.sh` | Device and simulator links, embedded extension bundle IDs |
| `scripts/simulator-replica.sh` or build **Simulator Replicas** on My Mac | Mac and a newly created iOS simulator exchange encrypted records, edit offline, reopen and verify text, media, retries, privacy and account fences. Xcode writes `build/simulator-replica.log`. The script disposes of its own simulator. |
| **Benchmark Notes**, **Benchmark Tasks**, **Benchmark Journal** | Run each on an iOS simulator. Wait for 40 imports and the mounted editor verdict. These schemes use a temporary library. |
| `HARU_BENCH_COUNT=2500 scripts/bench.sh` | Optimized offscreen Mac benchmarks. Check every p95 line against the budget. |
| **Verify Haru** on My Mac | Signed development builds, entitlements, Vision and Keychain. Check the current run of `build/cloud/verification.log`. |
| **Live Haru** on My Mac | Signed development iCloud tests with temporary zones. Check the current run of `build/live-cloud.log` for all three round trips and cleanup. |

The simulator replica fixture uses real Rust/Loro stores and CloudKit record conversion with a test key exchange. The live Mac test uses Apple's private development database. Validate actual iCloud Keychain propagation separately using a signed-in test account on two devices. Keep personal libraries out of test runs.

## TestFlight preparation

1. Run `python3 scripts/check-release.py`. Each extension may only access its own capture inbox. Journal's database stays private. Check the migration exception in each Mac entitlement file before submission.
2. Run `scripts/archive.sh --unsigned` for a structural dry run. On the signing Mac, run `scripts/archive.sh` for local signed Release archives. Each run uses a new directory under `build/archives`. The scripts never submit a build or request changes to the developer account.
3. In Xcode Organizer, verify each selected build number and distribution team. Check the host and capture extension use the same version. Validate signing and the provisioning profiles for both. Run `python3 scripts/check-release.py --distribution` with the paths to the signed distribution app bundles after export. Development-signed archives are expected to fail this distribution check.
4. In CloudKit Console, review the development-to-production diff separately for `iCloud.dev.ianpark.haru-notes`, `iCloud.dev.ianpark.haru-tasks` and `iCloud.dev.ianpark.haru-journal`. Verify the private zone record type `UpdateBatch` and the optional fields `payload` (Bytes) and `asset` (Asset). Confirm pending writes are acknowledged after retries and large assets reopen. Keep development fixture zones out of production.
5. Obtain release approval before deploying a schema or uploading a build. After distribution, use disposable records on a test account. Test offline concurrent edits, airplane-mode restart, missing and restored keys, account changes, deletion, links and media on both platforms. Verify there are no Journal bodies in Notes, Tasks or the shared index.

## Interactive acceptance

- Use the Korean keyboard and mixed RTL text. Change apps during composition and during selection. Try Return, Tab, Shift-Tab, Delete, paste, link navigation, Undo and Redo.
- Enable VoiceOver, Reduce Motion and the largest Dynamic Type size. Check the calendar date, selection and busy state, graph list, focus order, editor commands and recovery prompts.
- Use a disposable writable calendar. Save a block, change the task and event independently, confirm conflict handling, then unlink. Verify cancellation, access denial and missing events leave tasks intact.
- Use a test repository with a read-only scoped credential. Verify private issue and pull request status, credential removal, revoked access, no automatic task completion and rule undo.
- Compare representative exports from each source app with imported counts, dates, hierarchy, ambiguous names, tags, non-ASCII text, media bytes and links. Keep the source exports until the comparison passes.
