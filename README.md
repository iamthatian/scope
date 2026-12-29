# Haru

Haru Tasks, Haru Notes and Haru Journal are independent macOS and iOS apps. Each owns its data and can run on its own. They use stable references and shared libraries for optional cross-app workflows.

## Build and run

On a new Mac, install Xcode and Rust, then run `cargo fetch --locked` and `./scripts/search-dictionaries.sh` once with network access. See [multilingual search](docs/architecture/multilingual-search.md) for the dictionary versions and benchmarks. For daily use, open `apple/Haru.xcworkspace`, select My Mac and build **Dogfood Haru** with ⌘B after quitting older copies. Check `build/cloud/verification.log` and `build/cloud/libraries.log` for PASS. Launch the signed apps from the repository root.

```sh
open build/cloud/HaruTasks.app
open build/cloud/HaruNotes.app
open build/cloud/HaruJournal.app
```

The three independent app schemes depend on HaruRust for Cargo and UniFFI. The **Haru Status** scheme checks the installed dogfood copies without replacing them. See [storage and sync](docs/architecture/SYNC.md) for migration details. The ad hoc builds from `./scripts/build.sh` use the old local files. Avoid editing those after migration.

## Task workflows

In **List settings → Task identifiers**, enable a prefix such as `HR`. Existing and new tasks get references. Choose whether to show them in lists and boards. Click the reference above a task title to copy it. **Copy link** keeps the UUID, so the link survives moves and prefix changes.

Search for `HR-104` in Tasks or use the task embed picker in Notes and Journal. The CLI and MCP accept the reference in place of the task ID, including `haru tasks complete HR-104`. Old prefixes remain searchable even when display is disabled.

Local libraries allocate sequential numbers. Once bound to sync, new tasks use seven-digit numbers derived from their UUIDs and checked against known assignments. If offline changes produce an ambiguous reference, search shows the matches and automation requires a UUID.

[Connect a GitHub issue or pull request and configure project rules](docs/product/TASK_RULES.md) on Mac or iPhone.

## CLI and MCP

Build with `cargo build --release --locked -p haru-cli`. Run `target/release/haru schema` to inspect the shared commands. See [Automation](docs/architecture/AUTOMATION.md) for standalone examples, signed app access, permissions and MCP setup.

## Repository guide

| Location | Responsibility |
| --- | --- |
| `crates/haru-model` | Domain identity, record validation and reference rules |
| `crates/haru-replica` | Loro snapshots, incremental operations and merging |
| `crates/haru-storage` | SQLite ownership, transactions, pending revisions and derived backlinks |
| `crates/haru-api` | Shared command types, grant levels and tool schemas |
| `crates/haru-cli` | Shell client, local libraries and signed macOS host transport |
| `crates/haru-mcp` | Stdio tool discovery, invocation and generation subscriptions |
| `crates/haru-core` | Domain operations, queries and connection management |
| `crates/haru-ffi` | UniFFI bindings linked by each Mac app |
| `apple/Apps` | Independent Tasks, Notes and Journal models and screens |
| `apple/Packages` | Core bridge, Apple platform services, reusable UI and editor sources compiled into the apps |
| `tests/durability` | Stale updates, domain ownership and transactional rollback |
| `tests/multiprocess` | Cross-app creation, completion, privacy, rebuild and reopen checks |
| `scripts` | Builds, icon generation, tests and isolated GUI builds |

Run `./scripts/check.sh` to build and verify all Mac products. Run `./scripts/check-shared-ui.sh` to type-check the shared SwiftUI controls, bridge, library and each app model against the iOS Simulator SDK. This does not build an iOS app. Use `cargo test --workspace --locked` for Rust tests alone. Run `swift test --package-path tests/interaction` for the [shared drag and toast timing tests and macOS visual baselines](docs/architecture/SHARED_PARSERS.md#native-interaction-tests). GUI test builds use temporary data. Use the signed apps in `build/cloud/` for daily work.

## Documentation

- [Localization workflow and checks](docs/architecture/localization.md)
- [Dogfood build and V1 decisions](docs/decisions/V1.md)
- [Target architecture](docs/architecture/ARCHITECTURE.md)
- [Library candidates](docs/architecture/POTENTIAL_LIBRARIES.md)
- [Original product brief](docs/product/README.md)
- [Feature research](docs/product/SLOP.md)
- [Interaction checks and benchmarks](docs/product/UX.md)

The default ad hoc builds use Loro locally. Run `./scripts/replicas.sh` for two isolated replicas. See [replication and development signing](docs/architecture/SYNC.md) before upgrading or enabling iCloud.

See [Release checks](docs/RELEASE.md) for simulator replication, performance tests, signed verification and archive validation.
