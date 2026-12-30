# Replication on macOS

Quit all older Haru builds and back up the Local directory before upgrading. The first open of a version 1 domain database generates Loro history for existing rows and queues initial updates in the upgrade transaction. Start a second device with an empty library. Migrating two copies of a pre-Loro database separately creates independent text histories.

## Ownership

Each app compiles the same Rust code through UniFFI. A task created or completed from Notes or Journal commits to the Tasks store and its outbox. Only Tasks schedules those uploads, so a change may wait for Tasks to run. Each product has its own private CloudKit database, account binding and engine cursor. Integration indexes stay local.

Rust stores one Loro snapshot per entity. The body uses LoroText. Each tag membership is a separate map key. Other fields, including the array of links, are individually stored map values. Concurrent changes to the same array resolve as a whole. Trash is a replicated field. Local revisions serve optimistic concurrency checks and stay off the wire. Each save atomically updates the projection, snapshot, generation and outbox.

Swift sends immutable UpdateBatch records to the HaruData zone. Record names are u1- plus the SHA-256 digest of the envelope. Rust encodes a version, domain, entity ID and incremental Loro update. Payloads over 700,000 bytes use a CKAsset. SQLite files never travel. An acknowledgement retires only its exact packet. Rust stores missing dependencies in an inbox, deduplicates replay and quarantines invalid updates. The adapter stops on failed imports before advancing the engine cursor. Account changes pause sync. Reopen with the original account.

History currently grows with every save. There is no cloud history compaction, permanent erasure or automated recovery from deleting the CloudKit zone. Enabling sync includes queued history and Trash.

## Collections, scheduling and local search

Database version 4 adds a per-domain FTS5 trigram index built from existing titles and bodies on first open. Rust updates it within the local save, import or replica merge transaction. Text is NFC-normalized and lowercased. One- and two-character queries use literal substring scans. The index and result sets stay local. A saved search replicates the query and filter settings in a single map field. The platform converts calendar selections to a half-open interval. Rust applies those bounds together with attachment, tag, collection and pin or favorite predicates. Saved filters are evaluated against the current SQLite projection.

Projects, areas, folders, journals, templates, saved searches and tags have independent Loro documents in their owning app. The load command separates those documents from user content. A reference to a missing collection can resolve when later updates arrive. Old folder and project strings map to stable virtual identities prefixed with `legacy:`. Renaming an old collection creates its document without rewriting child records. Newly created collections use `group:` and a UUID. Local parent changes reject cycles. When concurrent moves create cycles, the displayed hierarchy ignores the parent of the smallest ID in each cycle.

Each task stores one optional `taskDate` object as a single replicated value. Its `kind` is `day`, `instant`, `dayRange` or `timeRange`. The bridge encodes `start` and optional `end` as Foundation reference seconds with an IANA `zone`. Day endpoints are local day boundaries and include the final day. Timed intervals exclude the final instant. An explicit midnight instant retains its precision. The effective deadline is the last endpoint. `estimate` holds expected minutes independently of reserved time.

Older rows resolve on read. A compatible Start and Due pair forms a range. Otherwise Due takes precedence over Planned, followed by Start. A timed Planned value with a positive duration and no Due becomes a timed range. Ambiguous midnight values resolve as days. Duration also supplies the original estimate. The first schedule rewrite preserves the original values in `legacySchedule`. The inspector flags conflicting values for review. Clearing a migrated date keeps its backup without reactivating it.

## Text representation and upgrades

Update all three apps on every replica together. Unversioned text uses packet format 7. The reader accepts envelopes 1 through 9 for earlier non-v2 protocols. Rich documents require v2. Readers reject format 10 packets and v1 snapshots. Opening an older database containing v1 documents fails without rewriting those documents.

Semantic document v2 uses packet format 11. LoroText holds the visible text and independent non-expanding style, block ID, object ID, attachment and payload marks. A separate field stores the identity of an empty final paragraph. After merges, the replica derives typed blocks and block-local UTF-16 ranges. Typed table cells travel together in one payload. Concurrent edits to the same table resolve at the object level.

### Reconciliation and recovery

Schema 14 checks existing schema 13 databases before publishing the new version. A direct upgrade from older pre-production formats retains the original schema 13 conversion. Keep future document converters inside the immediate upgrade transaction, before `finish_upgrade`. A normal reopen skips reconciliation. A load encountering malformed JSON or unsupported document data retries once after reconciliation.

The check compares each local row against the committed Loro head. It verifies identity, revision, title, body, canonical formatting, block and object identities, embeds, attachment metadata and boards. Local task rollups can differ. Both search indexes are rebuilt in the same transaction. A change to visible documents advances the generation and forces a full catalog refresh.

* When the snapshot is valid, Haru stores the original row and snapshot in `document_recovery` and displays the history projection. Library Recovery lets the user compare both versions, export the original JSON, accept history or save validated original content as a new revision.
* An unreadable or missing snapshot isolates that document. The original bytes, pending revision and sync packets remain in the database. Retry rechecks the history. A user can save valid content under a new identity without inheriting the damaged history. Orphan snapshots remain isolated.
* Pending review blocks writes to the affected identity, withholds uploads and acknowledgements, and stages incoming changes in the inbox. Accepting a version replays waiting changes transactionally. Copying out leaves the old identity isolated. Normal edits and sync continue for other documents. Automatic backup rotation pauses during review.
* If the upgrade transaction itself fails on a recognized schema 13 or newer library, Haru rolls it back and uses SQLite query-only mode. Library Recovery offers retry and readable JSON export. Restoring a daily or encrypted backup creates and verifies a separate local database for the next launch. The original stays in place. The restored copy does not sync or populate the shared link index. Users can switch back on the next launch.

Foreign databases, unsupported newer schemas, missing keys and unreadable SQLite files still fail closed. Recovery copies and reviewed originals remain local. Exported JSON is unencrypted.

### Legacy documents

The editable and searchable body is a projection. Within LoroText each list paragraph starts with a U+FFFC anchor. Three independent, non-expanding marks store item type and optional starting number, indentation, and completion. Heading and quote prefixes use the item mark with a paragraph value. Unmarked U+FFFC characters remain ordinary text. A stack of indentation levels determines siblings and parents. The projection computes ordinals after merges. Two peers upgrading one old paragraph can create adjacent anchors, which project as one marker.

AppKit edits a text projection and Rust diffs its contents against LoroText. Nesting is positional. Moving children across parents does not provide the independent identity of a tree move. Bold, italic, strikethrough, inline code and link destinations use independent Loro marks. Rust reconstructs the Markdown projection at read time. The parser only lowers syntax that survives an exact round trip. Ambiguous markup stays literal, as do fenced code blocks and Markdown table text. Undo uses AppKit's local history. A refreshed remote projection bypasses input rules and remaps selection in the unchanged prefix and suffix. This is not a durable cross-device undo log.

## Attachments

Database version 5 adds an app-private media table. A file is addressed by the SHA-256 digest of a binary packet containing a format header, owning domain and original bytes. Each file has a 32 MiB limit. The document holds a Markdown link with the `haru-file:` scheme. The file, reference, derived index and outbox updates commit together. A file on its own line owns its preceding separator so concurrent deletion and replacement preserve paragraph boundaries.

The same immutable packet can arrive before or after the Loro update. A missing file remains unavailable until the packet arrives. The app verifies the domain and digest on receipt. Retry and deduplication use the existing transport. Unreferenced bytes remain stored for undo and old replicas. There is no garbage collection yet. JSON archives include only referenced files, including references in templates and Trash. Export fails if a referenced file is missing.

Database version 7 stores extracted attachment text in a local `recognized` table. The search index uses that text only for documents referencing the file. Extraction results stay out of Loro, CloudKit and JSON archives. Run recognition again on a new device.

Database version 8 fences older writers that omit task place reminders and Journal reflection fields. A task's selected location and trigger settings share one Loro field. A journal entry's mood, place label and activity list use separate fields. Concurrent edits to the same list resolve to a single value. Review statistics are computed from current entries and device calendar boundaries. Journal never publishes reflection fields in the integration database.

Journal can display a day of Apple Calendar events during an explicit review. Tasks reads Apple Calendar events into memory through EventKit. Confirming a time block sends the task title, times and a `haru-tasks://task/` link to the selected calendar. Calendar events are outside the Haru replication stream.

## Recovery

Each library keeps local SQLite bookmarks into its Loro history. Each bookmark contains the prior revision, local checkpoint time and encoded Loro frontiers. The bookmark and the replacement snapshot commit in the same transaction for local edits and incoming changes. Checkpoints retain the 30 most recent revisions plus the last checkpoint of each of the last 48 hours with edits. Pruning a bookmark leaves Loro history intact. The history starts with the first edit after installation.

A preview reads a fork at the chosen frontiers. Restore checks the current revision and emits a new ordinary update with the old body and title. Peers receive this new edit through the normal outbox. Checkpoints themselves remain local.

Optional daily backups are portable archives. The Rust reader verifies that the same generation was visible before and after gathering records and media. A backup does not include the live CloudKit cursor, replica identity, version bookmarks, access permissions or extracted attachment index.

## Local verification

Run `./scripts/replicas.sh` from the repository root. It uses separate temporary directories, launches a fresh process per phase, and exchanges packets through local files after CKRecord conversion. It exercises both replicas without opening app windows or contacting Apple. CKSyncEngine scheduling, push delivery and Apple servers require a signed test. Run `./scripts/check.sh` for the complete local suite.

## Live development verification

In Xcode, select the shared **Live Haru** scheme on My Mac and press ⌘B. This explicitly runs network tests using the signed-in iCloud account and Apple’s development services. Check `build/live-cloud.log` for **PASS live suite**. Build success alone does not establish test success. Switch back to an individual app scheme before using ⌘R.

The dedicated LiveTest configuration compiles a headless entry point. It runs separate processes for seeding, migration, cross-app access, upload, download, reverse edits and verification. Replica A starts with synthetic text and an attachment larger than the inline limit. A SQLite backup captures committed WAL frames, preserves the original file and refuses to overwrite an existing destination. The integration index is derived. Journal stays outside shared containers. Notes and Journal verify access to the same Tasks and Integration groups. The development profiles for these tests include `group.haru.tasks` and `group.haru.integration`, plus `group.haru.notes` for Notes.

Each app uses a disposable `HaruTest-<UUID>` zone in its own private database. Manual send and fetch through CKSyncEngine let a second, empty replica verify the attachment and send a return edit. The first replica reopens with its saved engine state. The suite removes disposable zones and clears that run’s local fixtures on success. Tests leave the normal library, sync preference and HaruData zone alone. Push scheduling, separate physical devices, production deployment and cutover of existing user libraries require separate validation.

## Automatic development signing

Open `apple/Haru.xcworkspace` and choose My Mac. Each native app scheme uses team NY5862KS94 and its own CloudKit and push entitlements. Build **Verify Haru** with ⌘B to build all three, verify signatures against the development profiles and copy the signed apps into `build/cloud/`. Check the final PASS in `build/cloud/verification.log` after the build. For debugging, run an individual product scheme. The signed Mac builds are sandboxed. Tasks uses `group.haru.tasks`, Notes uses `group.haru.notes`, and the rebuildable integration index uses `group.haru.integration`. Journal stores its SQLite database under Application Support inside its private app sandbox.

Build **Dogfood Haru** to verify and prepare all three libraries in order. On first open each signed app has a temporary read-only entitlement for its own legacy folder under `~/Library/Application Support/Haru/Local/`. It takes a SQLite backup including committed WAL frames and publishes it only if the destination is absent. The source is retained for rollback. The old combined prototype is excluded. New changes never flow back to those legacy files.

Build **Haru Status** to refresh `build/cloud/libraries.log` without replacing the running apps. This reports record counts, integrity, sync preference, account binding, cursor and queue counts without logging content.

The signed and ad hoc builds share bundle IDs but use different stores after migration. Quit older copies before opening a signed app. Enable sync only for a library you want uploaded to the development environment, including Trash and change history.

## Legacy manual signing

This legacy script uses the old storage layout and can overwrite signed dogfood builds. Use Xcode after migration. For pre-migration development, provide one macOS Apple Development profile per product being built, with development push and CloudKit enabled. Match each app to its own container.

| Profile | Bundle ID | Container |
| --- | --- | --- |
| Tasks.provisionprofile | dev.ianpark.haru-tasks | iCloud.dev.ianpark.haru-tasks |
| Notes.provisionprofile | dev.ianpark.haru-notes | iCloud.dev.ianpark.haru-notes |
| Journal.provisionprofile | dev.ianpark.haru-journal | iCloud.dev.ianpark.haru-journal |

Set HARU_SIGN_IDENTITY to the signing identity and HARU_PROFILE_DIR to the directory containing the profiles. Run `./scripts/cloud-build.sh` for all three or append a product name. Signed development bundles appear in `build/cloud/`. This path retains the regular dogfood data directories and bundle IDs. Quit the ad hoc builds first. Use clean macOS user accounts for disposable tests.

On two Macs with the same test iCloud account, open the signed products and choose File → Enable iCloud Sync in each. Create a note, derive a task and write a journal entry. Choose Sync Now first on the source and then the destination. Verify the text and links. Edit opposite ends offline, reconnect, sync both ways, quit and reopen. Check both edits survive and the linked task has the same completion state. Repeat without Sync Now to test automatic delivery.


Database version 6 fences older writers from dropping task planning fields and saved-search deletion markers. Opening a v5 database only updates the version marker. Each dependency uses a separate Loro map key. Concurrent additions survive a merge. Waiting and reminder eligibility are derived from the task projection. A recurring task retains its identity. Its rule and history each use one Loro map field. Concurrent changes to the same field resolve to one value, so diverging offline edits to a series do not retain both versions of that history.

## Capture permissions and private text

Each app and its share extension need a separate capture group named `group.haru.capture.notes`, `group.haru.capture.tasks` or `group.haru.capture.journal`. Register the extension IDs by appending `.capture` to the host bundle IDs. Refresh development profiles for the hosts and extensions. Enable HealthKit for the iPhone Journal host. Capture groups hold pending plain-text drafts only. Journal's database remains private to Journal. No extension has access to a database, integration index or CloudKit container.

Private text is a binary attachment. The platform encrypts UTF-8 text using CryptoKit AES-GCM with a random nonce and a 256-bit key derived from the passphrase using CommonCrypto PBKDF2-HMAC-SHA256 with 600,000 iterations and a random 16-byte salt. The version header and salt are authenticated. Rust and Loro receive the encrypted attachment and its ordinary content-addressed link. Neither the device interface lock nor this attachment format encrypts existing SQLite databases, cleartext history or previous cloud records.


### Default library encryption

Each device automatically creates a separate random 256-bit key for each library on first use. A local marker identifies which device-only Keychain entry to load. HKDF separates database, backup and sync keys by library and purpose. The Rust bridge receives the derived database key separately from the serialized command. SQLCipher encrypts the SQLite database including Loro state, queued changes, search data and media. On first protected open, an exclusive lock and checkpoint precede export to a sibling file. Haru verifies integrity and table counts before atomic replacement. Close other clients before conversion.

Daily backup files and new CloudKit payloads use AES-GCM with the filename or record name authenticated. Explicit user exports are readable. Old immutable cloud records, previous exports, original migration sources, share drafts, system snapshots and the shared backlink index are outside this conversion. CloudKit still sees record identifiers, sizes and timing. The marker and local root key stay on the device. Each new encrypted upload carries a digest identifying its derived sync key. iCloud Keychain shares the derived sync key with the same app on other devices. A missing sync key pauses processing until it becomes available. The sender’s recovery key can also supply the derived sync key without replacing the receiver’s local key. Older clients may continue uploading readable data. Conversion does not securely erase old storage blocks.
