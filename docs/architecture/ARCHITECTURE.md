# **Haru — system architecture**

V1 ships three independently purchasable applications. Tasks, Notes and Journal each own their schemas, local databases, user interfaces and synchronization lifecycles. HaruKit supplies shared infrastructure and typed domain operations. See [V1.md](../decisions/V1.md) for the current build and its limitations. This ownership decision supersedes older shared-store proposals below.

## **1. Architectural principles**

| Principle            | Implementation consequence                                                    |
| -------------------- | ----------------------------------------------------------------------------- |
| Apple-exclusive      | Build directly for macOS, iOS and iPadOS                                      |
| Local-first          | All ordinary application operations execute against local data                |
| Offline-first        | Internet connectivity is never required for editing existing local data       |
| Shared information   | Entities retain their identity across applications                            |
| Native UX            | Each application follows its own platform and interaction conventions         |
| Eventual consistency | Replicas converge when synchronization becomes available                      |
| Data ownership       | No Haru account or mandatory developer-operated service                       |
| Upfront purchase     | No recurring payment required for ordinary functionality                      |
| Minimal complexity   | No speculative networking, distributed infrastructure or backend abstractions |

Share persistence and replication libraries. Keep each product’s schemas, state and navigation independent.

See [Native workspaces](NATIVE_WORKSPACES.md) for pane ownership, migration status and verification.

## **2. High-level system architecture**

No developer-operated servers. Each Apple device maintains its own local replica of the user's data.

Apple supports both [App Group containers](https://developer.apple.com/documentation/xcode/configuring-app-groups?changes=l__1\&utm_source=chatgpt.com) shared by multiple applications and [CloudKit containers](https://developer.apple.com/icloud/cloudkit/designing/?utm_source=chatgpt.com) accessible by multiple applications. These two mechanisms are foundational to Haru.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://developer.apple.com\&sz=32)

Apple Developer Documentation+1



## **3. Full technology stack**

| Layer                              | Technology                                          |
| ---------------------------------- | --------------------------------------------------- |
| Language — shared core             | Rust                                                |
| Language — Apple application layer | Swift                                               |
| Desktop UI                         | SwiftUI + AppKit                                    |
| Mobile UI                          | SwiftUI + UIKit                                     |
| Rich-text editing                  | TextKit 2, with a Haru document adapter             |
| Canvas rendering                   | Core Graphics                               |
| Rust–Swift FFI                     | UniFFI                                              |
| Domain data and validation         | Haru Core                                           |
| Replication                        | Loro                                                |
| Database                           | SQLite, via rusqlite                                |
| Full-text search                   | SQLite FTS5                                         |
| Attachment storage                 | Filesystem + content-addressed blobs                |
| Cross-app local sharing            | Apple App Groups                                    |
| Cross-app notifications            | Darwin notifications + database revision tracking   |
| Remote synchronization             | CloudKit private database                           |
| Cloud synchronization scheduling   | CKSyncEngine, subject to multi-app validation       |
| Large cloud attachments            | CKAsset                                             |
| Credentials                        | Keychain                                            |
| Local account identity             | Apple Account association                           |
| Native calendar integration        | EventKit                                            |
| System search                      | Core Spotlight                                      |
| Automation and shortcuts           | App Intents                                         |
| Widgets                            | WidgetKit                                           |
| Notifications                      | UserNotifications                                   |
| Purchases                          | StoreKit 2 / App Store                              |
| Crash diagnostics                  | MetricKit                                           |
| Logging                            | OSLog + Rust tracing                                |
| Testing                            | Cargo tests, XCTest, XCUITest, property-based tests |
| CI/CD                              | GitHub Actions + macOS runners + TestFlight         |

I would retain Rust because Loro and the replication engine are central to the architecture, and Rust is well suited to implementing durable storage and transactional state transitions. However, all platform-facing functionality should remain native Swift.

There should be no generic UI framework, Electron runtime, embedded web application or custom backend service.

## **4. Repository structure**

This is the target monorepo layout; the `apple/` tree shows the current Swift source organization and ownership boundaries. The [repository guide](../../README.md) lists implemented components. V1 includes Tasks, Notes and Journal. Each owns its domain model. The three apps share infrastructure and a reference protocol. The former `HaruSharedUI` and `HaruUI` packages were dissolved; shared pieces now live in the six shared UI packages below, and product-specific views live in `Apps/<Product>/Features`.

```plaintext
haru/
├── Cargo.toml
├── crates/
│   ├── haru-model/
│   │   └── src/
│   │       ├── identity.rs
│   │       ├── entity.rs
│   │       ├── relation.rs
│   │       ├── note.rs
│   │       ├── task.rs
│   │       ├── project.rs
│   │       ├── event.rs
│   │       ├── journal.rs
│   │       ├── canvas.rs
│   │       └── tracker.rs
│   │
│   ├── haru-storage/
│   │   └── src/
│   │       ├── database.rs
│   │       ├── transaction.rs
│   │       ├── migration.rs
│   │       ├── projection.rs
│   │       ├── search.rs
│   │       └── blob.rs
│   │
│   ├── haru-replica/
│   │   └── src/
│   │       ├── document.rs
│   │       ├── operation.rs
│   │       ├── snapshot.rs
│   │       ├── version.rs
│   │       ├── reconciliation.rs
│   │       └── checkpoint.rs
│   │
│   ├── haru-core/
│   │   └── src/
│   │       ├── workspace.rs
│   │       ├── command/
│   │       ├── query/
│   │       ├── document/
│   │       ├── recurrence/
│   │       ├── sync/
│   │       ├── import/
│   │       └── export/
│   │
│   └── haru-ffi/
│       └── src/
│           ├── workspace.rs
│           ├── commands.rs
│           ├── queries.rs
│           ├── editor.rs
│           └── sync.rs
│
├── apple/
│   ├── Haru.xcworkspace
│   ├── Packages/
│   │   ├── HaruCoreBridge/      Rust FFI bridge
│   │   ├── HaruPlatform/        platform services
│   │   ├── HaruCloudKit/        synchronization
│   │   ├── HaruDocument/        document semantics and transactions
│   │   ├── HaruEditor/          native AppKit document editing
│   │   ├── HaruDesign/          Colors, ComponentStyles, Metrics, Typography
│   │   ├── HaruInteraction/     DragDrop, Focus, Keyboard, Ownership, Pointer, Selection
│   │   ├── HaruPresentation/    Confirmations, Coordination, Feedback, Menus, Modals, Palettes, Popovers, Tooltips
│   │   ├── HaruComponents/      Attachments, Buttons, Calendar, Canvas, Capture, Controls, Editor, Forms, Graph, Inputs, List, Outline, Pickers, Settings
│   │   ├── HaruRendering/       Inline, Instrumentation, Reuse, Viewport
│   │   └── HaruWorkspace/       Chrome, Panes, Sidebar, Window
│   │
│   └── Apps/
│       ├── Mac/                 shared desktop composition (Application, QuickCapture)
│       ├── Notes/               Model.swift, Notes.swift, Features/{Board,Inspector}
│       ├── Tasks/               Tasks.swift, Model.swift; Window, Workspace, Navigation, Sidebar, Detail, Views, Features
│       └── Journal/             Model.swift, Journal.swift, Features/{Editor,List,Maps,Media}
│
├── tests/
│   ├── replication/
│   ├── durability/
│   ├── multiprocess/
│   ├── migration/
│   └── fixtures/
│
├── benchmarks/
├── scripts/
└── docs/
    ├── architecture/
    ├── decisions/
    ├── data-model/
    └── sync-protocol/
```

### **Dependency direction**

`haru-core` coordinates the other crates. Storage and replication should not depend on application-specific UI or each other unnecessarily.

Swift uses packages as ownership boundaries rather than separate modules. The target layering runs from `Apps` through `HaruWorkspace`, `HaruComponents`, and `HaruPresentation`/`HaruInteraction`/`HaruRendering` down to `HaruDesign` and platform APIs; a layer may depend on the layers below it. `HaruCoreBridge`, `HaruDocument`, `HaruEditor`, `HaruPlatform` and `HaruCloudKit` keep their own boundaries; UIKit targets cannot depend on `HaruEditor`.

- `HaruDesign` holds colors, typography, metrics and component styles. `HaruInteraction` holds ownership, pointer, focus, keyboard, selection and drag/drop. `HaruRendering` holds inline rendering, reuse, viewport and instrumentation.
- `HaruPresentation` owns transient presentation: coordination, tooltips, menus, popovers, modals, confirmations, feedback and palettes. `HaruComponents` composes reusable controls and content surfaces from the lower layers: attachments, buttons, calendar, canvas, capture, controls, editor surfaces, forms, graph, inputs, lists, outline, pickers and settings.
- `HaruWorkspace` owns desktop workspace chrome, panes, sidebar and window composition; macOS-only source is guarded by `#if os(macOS)` so shared packages still compile for iOS.
- Product-owned models and views belong to `apple/Apps/<Product>`; product-only UI lives under `Features/<Feature>`. New shared code must not acquire product-domain dependencies. Existing product-coupled files in shared packages are transitional and move to their product when that boundary is refactored.

Source discovery is recursive. `scripts/build.sh`, the check harnesses, test scripts and the Xcode projects discover Swift files with recursive globs (`**/*.swift`) or synchronized groups, and the phone projects include the per-product `Features` groups. Put new files in the package or app subdirectory that names their ownership instead of adding files to a package root to satisfy a flat collector.

Do not create dozens of crates for every domain. Start with these five and split further only when an actual dependency boundary emerges.

# **Data architecture**

## **5. Shared identity and domain-specific models**

This is the most important part of Haru. Synchronization is largely an infrastructure concern. Shared entities are what make the product distinctive.

Every meaningful user-created object receives a persistent identity.

```rust
struct EntityHeader {
    id: EntityId,
    kind: EntityKind,
    created_at: Timestamp,
    updated_at: Timestamp,
    lifecycle: Lifecycle,
}

enum EntityKind {
    Note,
    Task,
    Project,
    Event,
    JournalEntry,
    Canvas,
    Tracker,
    Measurement,
    FocusSession,
    Collection,
    Tag,
}
```

These are typed domain entities, not generic unstructured JSON objects.

Avoid turning Haru into an EAV database or a universal Notion-like object system.

### **Shared versus application-specific entities**

| Entity        | Primary application | Other consumers          |
| ------------- | ------------------- | ------------------------ |
| Note          | Notes               | Journal, Tasks, Canvas   |
| Task          | Tasks               | Notes, Apple Calendar, Journal |
| Project       | Tasks               | All applications         |
| Journal entry | Journal             | Notes, Tracker           |
| Canvas        | Notes               | Notes, Projects          |
| Tracker       | Tracker             | Journal, Apple Calendar        |
| Measurement   | Tracker             | Journal                  |
| Focus session | Tasks / Tracker     | Apple Calendar, Journal        |
| Collection    | Shared              | All applications         |
| Tag           | Shared              | All applications         |

The owner controls storage, validation, lifecycle and sync. Other applications use its typed domain operations.

## **6. Relationships are first-class**

Relationships should be explicitly represented rather than hidden inside strings, URLs or duplicated objects.

```rust
struct Relation {
    id: RelationId,
    source: EntityId,
    target: EntityId,
    kind: RelationKind,
}

enum RelationKind {
    References,
    Contains,
    BelongsToProject,
    ScheduledAs,
    DerivedFrom,
    Blocks,
    Measures,
    AttachedTo,
}
```

A task referenced in a note is not a separate copy of the task. It is a reference to the same entity.

Completing it in Tasks changes its representation in Notes, Apple Calendar and Journal automatically.

This eliminates the need for application-to-application synchronization entirely.

## **7. Document granularity**

Do not put the user's entire workspace inside one enormous Loro document.

Instead, partition replicated state by independently editable aggregate.

| Object         | Replication unit                                                       |
| -------------- | ---------------------------------------------------------------------- |
| Note           | One Loro document                                                      |
| Journal entry  | One Loro document                                                      |
| Task           | One small Loro document                                                |
| Project        | One Loro document                                                      |
| Apple Calendar event | One small Loro document                                                |
| Canvas         | One Loro document                                                      |
| Collection     | One Loro document                                                      |
| Tracker        | One definition document plus separately persisted measurement entities |

This prevents opening a shopping list from requiring Haru to load ten years of journal history.

It also permits incremental loading, independent synchronization and localized corruption recovery.

The cost is that operations spanning multiple documents are not automatically atomic across devices. They can be committed atomically on the local device, but remote references must tolerate eventual arrival of their targets.

## **8. Loro's responsibilities**

Loro should be the canonical representation of mutable, replicated application data.

| Data                    | CRDT representation               |
| ----------------------- | --------------------------------- |
| Note text               | LoroText                          |
| Rich-text formatting    | LoroText marks                    |
| Document outline        | LoroTree                          |
| Reorderable collections | Movable list                      |
| Task attributes         | Map                               |
| Event attributes        | Map                               |
| Canvas objects          | Maps with stable identities       |
| Canvas z-order          | Movable list                      |
| Relations               | Identified records and references |
| Measurements            | Individually identified entries   |

Loro supports rich text, stable cursor positions and movable trees, all of which are relevant to Haru's editors.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://loro.dev\&sz=32)

Loro+1



However, Loro guarantees convergence, not business correctness.

For example:

| Concurrent operation                                | Required Haru policy                  |
| --------------------------------------------------- | ------------------------------------- |
| Two devices edit different paragraphs               | Merge                                 |
| Two devices change a task's priority                | Deterministic field resolution        |
| Two devices reorder tasks                           | CRDT ordering                         |
| One device deletes a task while another edits it    | Explicit deletion semantics           |
| Both devices create a task from the same note block | Deduplicate by stable origin identity |
| An event's start and end are edited separately      | Preserve a valid time interval        |
| A recurring task is completed twice                 | Deduplicate the recurrence occurrence |

Haru must implement these domain-level invariants. Simply wrapping every field in a CRDT does not solve them.

# **Persistence architecture**

## **9. Domain-owned databases**

| Owner | Production storage | Exposed data |
| --- | --- | --- |
| Tasks | group.haru.tasks/tasks.sqlite | Task operations, project references and authorized previews |
| Notes | group.haru.notes/notes.sqlite | Notes, folders and authorized references |
| Journal | Private container with journal.sqlite | Explicit references and selected excerpts |
| Integration | group.haru.integration/entities.sqlite | Rebuildable backlink metadata and preferences |

HaruKit is linked into each process. Each entity has one owner. Cross-app actions use the owner’s typed API with a stable domain and UUID. Every authoritative store has its own migrations, attachments, transactions and outbox. Use WAL for local concurrency. Never upload SQLite files as a synchronization protocol.

## **10. SQLite and Loro must not compete**

This distinction is critical.

**Loro owns replicated state. SQLite durably stores that state and exposes efficient query projections.**

SQLite projections are rebuildable. Loro documents and their durable updates are not disposable caches.

This gives us CRDT reconciliation without sacrificing relational query performance.

## **11. Database schema**

Conceptually, the database should contain four categories of tables.

| Category           | Tables                                                              | Purpose                          |
| ------------------ | ------------------------------------------------------------------- | -------------------------------- |
| Replication        | `documents`, `document_updates`, `document_snapshots`               | Canonical replicated data        |
| Domain projections | `entities`, `tasks`, `notes`, `events`, `relations`, `measurements` | Efficient application queries    |
| Synchronization    | `sync_outbox`, `sync_inbox`, `cloud_records`, `sync_state`          | Durable upload/download tracking |
| Local state        | `preferences`, `blob_index`, `migration_state`, `workspace_state`   | Device-specific infrastructure   |

For example:

```sql
CREATE TABLE document_updates (
    update_id   BLOB PRIMARY KEY,
    document_id BLOB NOT NULL,
    payload     BLOB NOT NULL,
    checksum    BLOB NOT NULL,
    created_at  INTEGER NOT NULL
);

CREATE INDEX document_updates_by_doc
    ON document_updates(document_id);

CREATE TABLE sync_outbox (
    record_id     TEXT PRIMARY KEY,
    payload_ref   BLOB NOT NULL,
    created_at    INTEGER NOT NULL,
    attempt_count INTEGER NOT NULL DEFAULT 0
);
```

The actual schema needs additional versioning, integrity constraints and upload state.

### **What happens when a task is completed?**

1

**Tasks issues CompleteTask**

A typed command crosses the Swift–Rust boundary.

2

**Open SQLite write transaction**

Read the latest committed state and validate the command.

3

**Apply Loro mutation**

Produce the incremental replicated update.

4

**Persist update and projection**

Store the CRDT update, task state and outbox entry together.

5

**Commit**

The operation is now durable on this device.

6

**Publish revision notification**

Other running Haru applications refresh affected views.

7

**Schedule CloudKit upload**

Remote synchronization happens independently of the UI.

The transaction must either succeed in its entirety or leave the previous state intact.

A crash must not produce a completed task without the corresponding replication update.

## **12. Multi-process concurrency**

Because Notes, Tasks and the other applications are separate processes, an ordinary Rust mutex or Swift actor is insufficient to coordinate all writes.

They only protect their respective processes.

Haru needs:

| Mechanism                   | Responsibility                                      |
| --------------------------- | --------------------------------------------------- |
| SQLite transactions         | Cross-process write serialization                   |
| Database revisions          | Detect stale in-memory state                        |
| Darwin notifications        | Notify other processes of potential changes         |
| Stable CRDT cursors         | Rebase text edits when content changes              |
| Schema compatibility checks | Prevent old app binaries from corrupting newer data |
| Bounded write transactions  | Avoid blocking other applications                   |

Two processes must never export independent operations using the same Loro peer identity and operation counters.

I would serialize mutations to a given document through its owning domain database and allocate CRDT writer identities safely. Cached documents must be refreshed against committed state before accepting mutations that depend on it.

Notifications are only invalidation hints. The database revision remains the authoritative way to detect missed changes.

**No permanently running Haru daemon should be required.** That architecture would be particularly problematic on iOS.

# **Synchronization architecture**

## **13. CloudKit record model**

CloudKit should not mirror the entire relational database table by table.

Instead, treat it as the persistent transport for Haru's replication data.

```plaintext
CloudKit container
└── Private database
    ├── HaruData zone
    │   ├── Workspace records
    │   ├── Document metadata records
    │   ├── Update batch records
    │   └── Snapshot records
    │
    └── HaruAssets zone
        ├── Attachment records
        └── Binary assets
```

Illustrative record types:

| Record type   | Contents                           |
| ------------- | ---------------------------------- |
| `Workspace`   | Workspace ID, format compatibility |
| `Document`    | Document ID, entity type, metadata |
| `UpdateBatch` | Immutable Loro updates             |
| `Snapshot`    | Checkpoint and its causal version  |
| `Attachment`  | Content hash, size, type, CKAsset  |

Update records should use stable, deterministic identifiers so that retrying a failed upload cannot create duplicate logical updates.

Large payloads use [CKAsset](https://developer.apple.com/documentation/CloudKit/CKAsset?utm_source=chatgpt.com), which stores files separately from their associated record metadata.

Neither full SQLite database files nor SQLite WAL files should ever be synchronized directly through iCloud.

## **14. Synchronization lifecycle**

CloudKit is responsible for delivery and persistence.

Loro is responsible for causal ordering and reconciliation.

SQLite is responsible for ensuring that neither local changes nor synchronization progress are lost during crashes.

### **Synchronization guarantees**

| Property               | Requirement                                               |
| ---------------------- | --------------------------------------------------------- |
| Delivery               | At least once                                             |
| Duplicate imports      | Safe                                                      |
| Upload retries         | Idempotent                                                |
| Update ordering        | Causally reconciled                                       |
| Offline edits          | Persist locally                                           |
| Failed uploads         | Remain in durable outbox                                  |
| Failed imports         | Retain original bytes for recovery                        |
| Synchronization cursor | Advance only after data is durably persisted              |
| Account changes        | Never upload previous account's data into another account |

Exactly-once network delivery is unnecessary. At-least-once delivery with idempotent processing is sufficient.

## **15. Domain synchronization ownership**

Each owner runs CKSyncEngine for its own private CloudKit container. Only Tasks uploads pending task operations, including operations committed by Notes or Journal through HaruKit. Upload may wait until the owning app next runs. Persist the engine state with incoming changes in the same domain. Synchronize Loro updates and stable references. Keep derived backlink indexes local and rebuildable.

## **16. Snapshots and history compaction**

Without checkpoints, a user who has used Haru for five years could accumulate millions of operations.

The basic policy should be:

| Mechanism           | Purpose                             |
| ------------------- | ----------------------------------- |
| Incremental updates | Cheap, frequent persistence         |
| Periodic snapshots  | Faster document loading             |
| Update batching     | Fewer CloudKit operations           |
| Local checkpointing | Remove redundant local update files |
| History compaction  | Bound long-term storage growth      |

However, **checkpointing and destructive history compaction are different operations.**

Loro's shallow snapshots discard older causal history. Updates concurrent with the retained history boundary may no longer be importable. Full snapshots also exclude pending imports that are waiting for causal dependencies.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://loro.dev\&sz=32)

Loro+1



retain full causal history and checkpoint periodically. Introduce destructive compaction only when there is a proven stale-replica recovery protocol.

It is preferable to use additional user-owned iCloud storage than silently lose edits from an old MacBook that has been offline for months.

# **Application architecture**

## **17. Individual applications**

Each application is a focused client of Haru Core.

**Haru Notes**

Capture and organize knowledge

Rich text, outlines, folders, backlinks, tables, embedded tasks, attachments, templates, code blocks and full-text search.

**Haru Tasks**

Plan and execute work

Inbox, projects, headings, Today, Upcoming, deadlines, recurring tasks, checklists, priorities, filters and focus sessions.

**Haru Journal**

Reflect and document life

Daily entries, rich text, prompts, media, linked events, completed tasks, tracked measurements and chronological navigation.

**Haru Tracker**

Measure progress

Habits, numeric measurements, goals, streaks, focus history, charts and journal integration.

Projects, tags, search, attachments and references are shared services, not additional standalone applications.

Focus can initially be a functionality of Tasks, with Tracker aggregating the resulting sessions. It does not require its own app.

## **18. Shared editor**

See [Editor transactions](EDITOR_TRANSACTIONS.md) for the current native editing lifecycle and benchmark commands.

Notes, Journal, task descriptions and textual Canvas cards should reuse one editing system.

```plaintext
HaruEditor
├── DocumentSession
├── BlockRenderer
├── TextLayout
├── Selection
├── Input
├── Formatting
├── Undo
├── EmbeddedEntity
├── Attachment
└── Clipboard
```

The editor should use TextKit 2 for native text layout and interaction, with Haru owning the document semantics and Loro owning replicated text operations.

| Concern              | Implementation                       |
| -------------------- | ------------------------------------ |
| Text rendering       | TextKit 2                            |
| Selection            | Native platform interaction          |
| IME                  | Native AppKit/UIKit text input       |
| Rich-text formatting | Loro marks                           |
| Document hierarchy   | LoroTree                             |
| Embedded tasks       | Entity references                    |
| Undo/redo            | Local operation-aware undo           |
| Clipboard            | Native pasteboard + portable formats |
| Markdown export      | Haru document serializer             |

Loro provides local undo semantics so that undoing an edit need not undo changes originating from other devices.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://www.loro.dev\&sz=32)

Loro



Do not maintain a separate full editor implementation for each app.

## **19. Native canvas**

Notes and Tasks share the native drawing host, camera and Core Graphics stroke primitives. Notes owns replicated board cards and attachment digests. Tasks keeps editable sketch source in PNG attachments. Spatial indices, transient motion and overview caches are local to the presentation layer. See [Native canvas](../canvas.md) for measurements and compatibility.

## **20. Application state and FFI**

Avoid making every SwiftUI component call into Rust individually.

The boundary should be command-oriented and query-oriented.

```rust
impl Workspace {
    fn execute(&self, command: Command)
        -> Result<CommandResult>;

    fn query(&self, query: Query)
        -> Result<QueryResult>;

    fn open_document(&self, id: EntityId)
        -> Result<DocumentSession>;

    fn subscribe(&self, observer: Observer)
        -> Subscription;

    fn pending_uploads(&self, limit: u32)
        -> Result<Vec<UploadBatch>>;

    fn import_updates(&self, updates: Vec<Update>)
        -> Result<ImportResult>;
}
```

Swift exposes this through observable view models:

```swift
@Observable
final class TasksViewModel {
    private let workspace: HaruWorkspace

    var tasks: [TaskViewData] = []

    func reload() async throws {
        tasks = try await workspace.todayTasks()
    }

    func complete(_ id: EntityID) async throws {
        try await workspace.completeTask(id)
    }
}
```

These are illustrative API shapes, not generated UniFFI bindings.

Rust owns long-lived document sessions and performs expensive operations away from the main UI thread. Swift owns presentation state, navigation, focus and native framework lifecycles.

# **Cross-application continuity**

## **21. Applications should share entities, not screens**

Consider the workflow we previously discussed for Haru.

Journal

**I want to release Haru in January.**

Create project from selected text.

Notes

**Haru release specification**

Create tasks from document blocks.

Tasks

**Implement synchronization**

The task retains its source note reference.

Calendar

**Tomorrow, 09:00–12:00**

Schedule a work session for the task.

Tracker

**2h 45m completed**

Record actual work against the project.

Journal

**Daily reflection**

Show completed tasks, events and measurements.

There are no import operations or synchronization steps between these apps on the same device.

They all operate on the same underlying data.

## **22. Deep links**

Every entity should have a stable, resolvable URI.

```plaintext
haru://note/{id}
haru://task/{id}
haru://project/{id}
haru://event/{id}
haru://journal/{id}
haru://canvas/{id}
haru://tracker/{id}
```

Externally, use app-specific URL schemes or associated universal links where appropriate. Do not rely on multiple apps registering the same URL scheme and letting the operating system choose arbitrarily.

A note referencing a task should render that task even if the Tasks application is not installed.

Opening the full task editing experience can launch Tasks when available.

This distinction allows each Haru application to remain independently useful.

## **23. Search**

Search should be implemented once.

SQLite FTS5 indexes materialized content across all entity types.

| Search scope         | Example                                 |
| -------------------- | --------------------------------------- |
| Application-specific | Search notes                            |
| Workspace-wide       | Find anything related to Haru           |
| Relationship-aware   | Find tasks belonging to a project       |
| Temporal             | Find journal entries from last December |
| Structured filters   | Find overdue incomplete tasks           |
| Backlinks            | Find everything referencing this note   |
| System-wide          | Search through Spotlight                |

No Elasticsearch, hosted vector database or AI embedding service is necessary.

Indexes are local derived state and should never consume CloudKit storage.

# **Assets, privacy and durability**

## **24. Attachment storage**

Attachments must be separate from CRDT document payloads.

Use content hashes for deduplication within the workspace.

```rust
struct AttachmentRef {
    hash: ContentHash,
    size: u64,
    mime_type: String,
    original_name: String,
}
```

This permits a PDF to appear in Notes, Journal and Canvas without creating three independent binary copies on the device.

Large attachments should support deferred downloading where the CloudKit access strategy permits it, and users should be able to reclaim local cache storage without deleting cloud data.

A file must be durably staged before the database commits a reference to it. Garbage collection must also account for pending uploads, historical references and offline replicas.

## **25. Privacy and account identity**

Haru should have no separate account system.

| Concern                | Mechanism                                        |
| ---------------------- | ------------------------------------------------ |
| Cloud authentication   | Apple Account                                    |
| Cloud storage          | Private CloudKit database                        |
| Local access           | Application sandbox / App Group entitlements     |
| Credentials            | Keychain                                         |
| Device data protection | Apple platform data protection                   |
| Journal privacy        | Local authentication / Face ID where appropriate |
| Analytics              | Local or explicitly opt-in                       |
| User content           | Never sent to Haru-operated services             |

If the user signs out of iCloud or switches to another Apple Account, Haru must stop synchronization against the previous account and isolate its pending updates.

It must never automatically upload one person's existing local workspace into another person's CloudKit database.

Private CloudKit storage should also not be marketed as unconditional end-to-end encryption. Apple's protection configuration and any Haru-specific encryption policy determine the actual guarantees.

## **26. Backup and portability**

Synchronization is not backup. An accidental deletion can synchronize to every device.

Haru should support independent recovery mechanisms.

| Mechanism           | Purpose                                                |
| ------------------- | ------------------------------------------------------ |
| Local snapshots     | Crash recovery and fast document loading               |
| Trash               | Recover intentionally or accidentally deleted entities |
| Document history    | Recover earlier content                                |
| Workspace backup    | Independent recoverable archive                        |
| Markdown export     | Notes and journal portability                          |
| CSV / JSON export   | Tasks, measurements and structured data                |
| ICS export          | Calendar portability                                   |
| PDF / SVG / PNG     | Canvas portability                                     |
| Native Haru archive | Complete entities, relations, assets and history       |

A complete workspace export should be capable of restoring Haru data independently of the user's current CloudKit database.

Users should not need Haru's servers, permission or continued operation as a company to access their exported information.

## **27. Deletion semantics**

Use an explicit lifecycle rather than immediately deleting every corresponding database row.

```plaintext
Active
  │
  ▼
Trashed ──────────► Restored
  │
  ▼
Purge requested
  │
  ▼
Safe physical reclamation
```

Logical deletion replicates. Physical garbage collection is a separate operation with stronger safety requirements.

make recovery conservative. Automatic permanent purging must not inadvertently allow an old offline replica to resurrect deleted data or cause the loss of legitimate concurrent edits.

# **Apple platform integration**

## **28. Native capabilities**

We should embrace the Apple ecosystem instead of implementing equivalent services ourselves.

| Framework              | Use                                       |
| ---------------------- | ----------------------------------------- |
| SwiftUI                | Shared native UI                          |
| AppKit                 | Advanced desktop interactions             |
| UIKit                  | Advanced mobile text and gesture handling |
| TextKit 2              | Text editing                              |
| Metal                  | Relationship graph                          |
| EventKit               | Access to system calendar data            |
| WidgetKit              | Today tasks, upcoming events, habits      |
| App Intents            | Shortcuts and automation                  |
| Core Spotlight         | System-wide search                        |
| UserNotifications      | Task reminders and scheduled alerts       |
| LocalAuthentication    | Protected journal or application access   |
| UniformTypeIdentifiers | File import/export                        |
| Share extensions       | Capture content into Haru                 |
| MetricKit              | Performance and crash diagnostics         |
| CloudKit               | Cross-device synchronization              |
| StoreKit               | Purchases                                 |

For EventKit, avoid making Haru and Apple Calendar simultaneously authoritative for the same event without an explicit synchronization contract.

External calendars can initially be displayed through an adapter. Haru-native events remain owned by Haru.

## **29. Automation and AI**

Do not build an AI backend.

Expose functionality through the existing typed command interface.

App Intents and Shortcuts provide substantial automation capabilities without infrastructure.

The [local CLI and MCP server](AUTOMATION.md) use the shared Rust command types and the native storage transactions. Signed macOS applications handle Apple service access.

# **Distribution and commercial architecture**

## **30. Application distribution**

Haru applications should be independently purchasable, with an optional discounted suite bundle.

| Product       | Distribution               |
| ------------- | -------------------------- |
| Haru Notes    | Individual paid app        |
| Haru Tasks    | Individual paid app        |
| Haru Calendar | Individual paid app        |
| Haru Journal  | Individual paid app        |
| Haru Tracker  | Individual paid app        |
| Haru Suite    | Discounted paid app bundle |

Apple supports [paid app bundles](https://developer.apple.com/app-store/app-bundles/?utm_source=chatgpt.com) containing up to ten applications, including applications that participate in universal purchase.

Paid bundles must offer a discount relative to buying the constituent applications individually.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://developer.apple.com\&sz=32)

Apple Developer+1



Universal purchase can cover macOS and iOS/iPadOS versions of an individual app. The suite bundle groups those separate products.

There is no need for a custom licensing server or subscription entitlement system for this initial model.

## **31. Operating costs**

| Infrastructure          | Required?                          | Recurring hosting cost  |
| ----------------------- | ---------------------------------- | ----------------------- |
| API servers             | No                                 | $0                      |
| Authentication servers  | No                                 | $0                      |
| SQL servers             | No                                 | $0                      |
| Object storage          | User's CloudKit quota              | $0 to Haru              |
| Relay servers           | No                                 | $0                      |
| Push servers            | No custom server for CloudKit sync | $0                      |
| Analytics backend       | No                                 | $0                      |
| Apple Developer Program | Yes                                | Standard membership fee |
| CI/CD                   | Yes                                | Depends on build usage  |

CloudKit storage and service limits still apply. Development, testing, customer support and distribution costs also remain.

There is no user-dependent Haru synchronization server bill.

# **Reliability and engineering standards**

## **32. Non-negotiable invariants**

These should become architectural tests, not merely documentation.

| Invariant                 | Meaning                                                             |
| ------------------------- | ------------------------------------------------------------------- |
| Local durability          | A successfully committed edit survives process termination          |
| Atomic mutation           | An edit and its outbox record commit together                       |
| Convergence               | Replicas receiving the same valid operations reach equivalent state |
| Idempotence               | Replaying an update does not duplicate data                         |
| Offline operation         | No ordinary edit requires a network response                        |
| Account isolation         | Data cannot leak between Apple Accounts                             |
| Cross-process consistency | Separate apps cannot overwrite committed state with stale snapshots |
| Recoverability            | Derived indexes can be rebuilt                                      |
| Referential tolerance     | Missing remote entities do not crash views                          |
| Migration safety          | Old app versions cannot corrupt incompatible databases              |
| Export completeness       | A full archive can reconstruct the workspace                        |
| Failure isolation         | CloudKit failure does not prevent local use                         |

## **33. Testing strategy**

| Test suite           | Critical scenarios                                           |
| -------------------- | ------------------------------------------------------------ |
| Domain tests         | Recurrence, task completion, date handling, relations        |
| CRDT property tests  | Random edits, duplicate imports, reordered delivery          |
| Persistence tests    | Interrupted commits, disk-full conditions, corrupt updates   |
| Multi-process tests  | Concurrent application writes, stale caches, migration races |
| CloudKit integration | Offline recovery, throttling, quota errors, account changes  |
| Upgrade tests        | Old and new application versions sharing storage             |
| Performance tests    | Large workspaces, long documents, large canvases             |
| Restore tests        | Reconstruct complete state from exported backup              |

Tests should deliberately terminate applications during synchronization and persistence operations.

A productivity suite cannot afford to silently lose the user's information.

## **34. Initial performance targets**

These are engineering budgets to validate on real devices, not measured performance.

| Metric                           | Target                              |
| -------------------------------- | ----------------------------------- |
| Warm application launch          | Under 300 ms                        |
| Cold application launch          | Under 1 second on target hardware   |
| Typical local query              | Under 10 ms                         |
| Task mutation                    | Under 20 ms                         |
| Editor input processing          | Under 4 ms typical                  |
| UI frame budget at 60 Hz         | 16.7 ms                             |
| UI frame budget at 120 Hz        | 8.3 ms                              |
| Full-text search                 | Under 100 ms for typical workspaces |
| Foreground cloud synchronization | Best effort, measured separately    |
| Idle application activity        | Minimal                             |

Synchronization latency should not be on the critical path of any ordinary editing operation.

# **Implementation roadmap**

## **35. Build order**

Do not implement all six applications simultaneously.

Build the shared foundation through actual application requirements rather than designing a framework in isolation.

Phase 0

**Architecture validation**

App Groups, UniFFI, Loro persistence, CloudKit, concurrent app access and synchronization ownership.

Phase 1

**Shared core**

Typed entities, SQLite, Loro updates, transactions, projections, search and export.

Phase 2

**Haru Notes**

Native editor, document hierarchy, attachments, backlinks, offline editing and iCloud sync.

Phase 3

**Haru Tasks**

Task management and the first production-quality cross-app entity integration.

Phase 4

**Haru Journal**

Reuse the editor, introduce chronological views and aggregate existing entities.

Phase 5

**Haru Calendar**

Scheduling, time blocking, recurrence and EventKit integration.

Phase 6

**Native canvas**

Extend shared native editing and replicated canvas operations.

Phase 7

**Haru Tracker**

Measurements, habits, focus history, progress visualization and suite integration.

I would prioritize Notes and Tasks because they validate both fundamental categories of Haru data: collaborative document structures and structured domain entities.

They also prove whether the shared-suite model delivers meaningful value before committing to the remaining applications.

## **36. What to prototype before committing**

| Risk                            | Prototype                                                         |
| ------------------------------- | ----------------------------------------------------------------- |
| Multi-app CloudKit integration  | Independent owner engines and durable cross-app edits |
| Multi-process SQLite + Loro     | Concurrent mutations from independent processes                   |
| Native rich-text editing        | TextKit 2 bound to Loro, including Korean IME and undo            |
| Crash durability                | Kill processes during local commits and cloud imports             |
| Cross-app release compatibility | Validate typed access across different domain schema versions                |
| Account isolation               | Switch Apple Accounts with pending unsynchronized edits           |
| Shared attachments              | Import, reference, download, evict and restore one binary asset   |

These are the areas that could materially alter the proposed implementation. In particular, CKSyncEngine ownership across independent apps has not been validated here.

# **Final consolidated stack**

**Applications**

Notes · Tasks · Journal · Tracker

**Native interface**

SwiftUI · AppKit · UIKit · TextKit 2 · Metal

**Platform services**

App Intents · WidgetKit · EventKit · Spotlight · UserNotifications

**Interoperability**

UniFFI

**Application core**

Rust · Typed domain entities · Commands · Queries

**Replication**

Loro · CRDT operations · Version vectors · Snapshots

**Persistence**

SQLite · WAL · FTS5 · Durable inbox/outbox

**Local data sharing**

App Groups · Revision notifications · Transactions

**Cloud synchronization**

CloudKit · Private database · CKAsset

**Security**

Apple Account · Keychain · Sandbox · Account isolation

**Distribution**

App Store · Universal purchase · Paid app bundles

## **What Haru deliberately does not contain**

| Excluded                        | Reason                                             |
| ------------------------------- | -------------------------------------------------- |
| iroh and P2P networking         | CloudKit sufficiently addresses synchronization |
| Custom cloud infrastructure     | Unnecessary recurring liability                    |
| Haru accounts                   | Apple Account already provides cloud identity      |
| Microservices                   | There is no application server                     |
| Distributed databases           | Local SQLite plus Loro is sufficient               |
| Generic synchronization plugins | Only one backend exists                            |
| Cross-platform UI framework     | Apple-exclusive native experience                  |
| Mandatory AI services           | No necessary role in core functionality            |
| Enterprise collaboration        | Outside personal productivity scope                |

**Haru is effectively a personal information operating system delivered through a suite of independent native applications.**

Its competitive advantage should come from the integration and quality of those applications, not from building more infrastructure than competitors. Stable entity references, domain-owned storage, CRDT replication and Apple's existing cloud infrastructure are sufficient foundations for the product.
