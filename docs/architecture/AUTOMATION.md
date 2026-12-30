# Haru automation

The `haru` executable provides a shell interface and an MCP server on standard input and output. Both use the command types in `haru-api`. The native UniFFI bridge decodes these types before dispatch. Rust owns domain validation, optimistic revisions, Loro writes, indexes, and the sync outbox. No MCP network listener or model API is involved.

## Build and try it

From the repository root, build the binary and run an isolated example.

```sh
cargo build --release --locked -p haru-cli
HARU="$PWD/target/release/haru"
ROOT=$(mktemp -d)
"$HARU" --root "$ROOT" notes create --title Ideas --body "Test note"
"$HARU" --root "$ROOT" tasks create "Check release notes" --due today
"$HARU" --root "$ROOT" tasks list --view today --json
"$HARU" --root "$ROOT" --grant journal:write journal append "First entry"
"$HARU" --root "$ROOT" --grant journal:read journal entries --date today
"$HARU" --root "$ROOT" search release --all
"$HARU" --root "$ROOT" summary --all --date today
```

A standalone root is an explicit local library with the same layout as HARU_TEST_DIR. The first write creates its database. Use this mode for tests or a deliberately separate, unencrypted library. The OS user who owns those files can access them directly. Never point it at a signed container. It has no CloudKit engine.

For the real Mac libraries, rebuild **Dogfood Haru** from the current checkout using Xcode. Open each app once to provision its store. Use `--apps "$PWD/build/cloud"` in place of `--root "$ROOT"`, or omit both options for apps in /Applications. An older app build cannot serve commands. The owning app obtains its own sandbox paths and Keychain material. The CLI never receives the key. Writes post the native change notification. The owning GUI app drives CloudKit delivery when it runs with sync enabled.

The signed app asks for permission when the first command arrives. A session lasts up to five minutes before another prompt. Journal also requires device-owner authentication. Apple Calendar actions ask for additional confirmation and require Calendar access already granted to the app. Use `calendarBlock` for a preview, `publishBlock` to create an event, and `calendarEvents` to read one day. The signed `ocr` command uses Vision or PDFKit and indexes the result locally. Standalone MCP sessions omit these platform operations.

## Permissions

Shell commands default to Notes and Tasks, with write access for edits. Explicit grants replace the defaults. MCP always requires explicit grants. Journal is excluded unless listed independently. Use one grant per app.

| Grant example | Scope |
| --- | --- |
| `--grant notes:read` | Read Notes, including attachments, history, trash and backups |
| `--grant tasks:write` | Read and edit Tasks, including completion and ordinary bulk changes |
| `--grant journal:write:group:UUID` | Read and edit items in one exact journal |
| `--grant notes:destructive` | Also trash, undo, restore versions and import archives |

Use the actual collection ID returned by `load` or `group`, including the `group:` prefix. No nested collections are implied. Whole-library operations, attachment fetches, history and subscriptions are unavailable with a collection grant. Rows may contain links, IDs or text referring to other items. Grants restrict the items a tool can retrieve. They do not censor the content of an authorized document.

Only authorize a trusted process. The optional `--actor` label is supplied by the launcher, not authenticated identity. The app stores the label, action, record ID, revision and time in a local audit table in the transaction that updates the library. Reads, CloudKit delivery and EventKit's external calendar changes are outside this log. A client can transmit anything it reads to its model provider.

## MCP configuration

Replace both absolute paths with your installation paths. Remove the `--apps` pair for /Applications. For isolated testing, use `--root` and the path to a seeded standalone library instead.

```json
{
  "mcpServers": {
    "haru": {
      "command": "/Users/ianpark/Development/haru-suite/target/release/haru",
      "args": [
        "--apps", "/Users/ianpark/Development/haru-suite/build/cloud",
        "--actor", "personal-assistant",
        "--grant", "notes:read",
        "--grant", "tasks:write",
        "mcp"
      ]
    }
  }
}
```

Use `tools/list` for the granted schemas. Names include `notes_search`, `tasks_list`, `tasks_complete` and `journal_append_day`. Call each authorized app's `daily_summary` tool to combine activity. `resources/list` exposes a generation counter per whole-app grant. Read or subscribe to `haru://tasks/generation` and requery on notification. Changes are coalesced on a two-second interval. A counter is a refresh signal, not a durable event log. In the shell, use `haru tasks watch`.

## Command reference

`haru schema` prints every app/action pair with its MCP name, minimum permission, input schema and platform requirements. Narrow it with `haru schema tasks taskChange`. Each operation accepts `--input` with a JSON object, `@file`, or `-` for stdin. Use `--stdin` for plain body text. Output is JSON unless Markdown is requested. Errors go to stderr with a nonzero exit status. Output files must be new.

```sh
haru notes get ID --format markdown
haru notes append ID "Next paragraph" --revision 2
haru notes update ID --revision 3 --fields '{"pinned":true,"aliases":["Plan"]}'
haru notes related ID
haru notes history ID
haru notes group --input '{"kind":"folder","name":"Research"}'
haru tasks create "Write report" --due tomorrow --fields '{"priority":2}'
haru tasks complete ID --revision 1
haru tasks taskChange --input '{"targets":[{"id":"ID","revision":2}],"command":"focus"}'
haru tasks organize --input '{"targets":[{"id":"ID","revision":3}],"command":"tag","name":"group:UUID"}'
haru tasks audit --limit 20
haru --grant journal:write journal append "Evening reflection" --date today
haru --grant journal:write journal update ID --fields '{"mood":"Calm","activities":["Reading"]}'
haru export --all --output ./backup
haru --root ./restored --grant notes:destructive notes importArchive @backup/Notes.json
```

Replace ID and revision with values from a read. MCP edits require observed revisions. Single-item CLI shortcuts can read the current revision automatically. Specify `--revision` in scripts to prevent overwriting a newer edit. Completing a recurring task advances the occurrence. Never retry a write after a lost connection without rereading its state. For Journal, appending text without an ID creates an entry if none exists on that day. If several entries match, specify the ID. Use `append ID TEXT` to target a particular entry.

Calendar strings accept today, tomorrow, yesterday or YYYY-MM-DD. Editable date fields also accept RFC 3339 instants. Numeric timestamps use Foundation seconds since 2001-01-01 UTC. The audit field `unixTime` uses Unix seconds. Selection offsets are UTF-16. A null value clears an optional editable field. A missing field leaves the value unchanged. Native import, batch creation and certain organization operations take JSON encoded inside the string field `data`. For media, compute `fileKey` from base64, reference the returned key in Markdown as `[name](haru-file:KEY)`, and submit the matching base64 value under `media.KEY` in the same edit.

Archive export includes trash and media. Exports are plaintext, including exports from protected libraries. Store them appropriately. Restore is atomic per app and requires a local library without a bound sync account. Undoable operations return a token in `name`. Supply it as `data` to `reverseSelection` with destructive permission. For text changes use `versions`, `previewVersion` and `restoreVersion`.

## Relationship graphs

The read-only `graph` action is available with whole-library read access. Its MCP tools are `tasks_graph`, `notes_graph` and `journal_graph`. The first object in `rows` contains the snapshot.

```sh
haru tasks graph --input '{"projection":"dependencies","projectID":"group:UUID","depth":0}'
haru tasks graph --input '{"focus":"UUID","direction":"incoming","depth":4,"hideCompleted":true}'
haru notes graph --input '{"projection":"backlinks","focus":"UUID","depth":1}'
haru tasks graph --input '{"projection":"all","focus":"UUID","relations":["references","blocks"]}'
haru tasks taskChange --input '{"targets":[{"id":"DEPENDENT","revision":2}],"command":"require","value":"PREREQUISITE"}'
```

Use the existing `release` command to remove a prerequisite. Pass unqualified local IDs as inputs. Join output nodes and edges by their domain-qualified keys. The default graph includes up to 500 nodes, nearest first when focused. Check `truncated` before interpreting results. Direction is `incoming`, `outgoing` or `both`. Depth accepts 0 through 12. A project or `ids` selects the starting set. Use depth zero for the induced subgraph. A single `focus` overrides the starting set.

Clients that supply their own layout can request `"flow":"spatial"` for up to 2,000 nodes. This skips server-side placement and routing. Ignore the geometry fields and use the domain-qualified keys to build a scene. In this flow, the `all` projection omits project membership edges and project nodes, so a focused traversal cannot reach siblings through their shared project. Task parent edges are still available through `parentOf`.

For task scheduling, pass `availability` to `schedule` with `start`, `end`, an IANA `zone` and optional `busy` intervals. Times are seconds since 2001-01-01 00:00 UTC. Include existing scheduled tasks in `rows` so the planner can avoid their reserved time. The response maps task IDs to proposed `taskDate` values in `suggestedDates`. Each eligible task uses its estimate or 30 minutes and must fit into one gap. To accept a suggestion, pass that value as `fields.taskDate` to `update` with the task's current revision.

The dependencies projection orders prerequisites before dependents. The `ready` array describes unblocked, open tasks outside Someday and active work. It does not apply a calendar window. The critical path is the longest duration-weighted chain in the displayed DAG, including completed work. Missing estimates or truncation suppress the estimate. Synced cycles are reported in `conflicts`. The planner ignores back edges from a depth-first walk ordered by stable IDs. Removing a conflict is an explicit, revision-checked edit.

Backlinks include pasted Haru links, Markdown destinations, reference properties and explicit item links. The all projection adds task hierarchy, project membership and duplicates. Native Notes and Tasks can discover incoming cross-app IDs from the shared index. Automation reads only its own store, including outbound link targets stored there. Journal never contributes to the shared index and other apps cannot traverse into Journal. Titles and excerpts stay in the source library. Geometry and filters remain local.

## Verification

`cargo test --workspace --locked` runs the CLI and MCP contract matrix with Python 3 in a temporary directory. A new portable command needs a successful test on every advertised app. The suite also covers encrypted UniFFI round trips, pending sync writes, stale revisions, restricted sessions and MCP resource updates. On macOS, `./scripts/check-automation.sh` also builds an isolated Swift test executable. It runs the portable MCP matrix through the app pipes, uses a disposable SQLCipher key, and decodes every committed library with the native models. Live approval prompts, Keychain, Calendar, Vision and iCloud require separate device verification.
