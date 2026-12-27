# Relationship graph

The shared Rust snapshot is the source of execution order and geometry for Swift, CLI and MCP. Loro stores task dependencies and references. Coordinates, routes and cycle exclusions stay local.

## Invariants

- Storage checks new dependencies inside the write transaction. After a merge, Haru visits the sorted prerequisite-to-dependent edges with petgraph's iterative DFS. An edge whose source finishes before or with its target is a back edge. Haru reports it as a conflict and excludes it from the effective graph. Deleting an edge can reactivate a previously excluded relation.
- Dependency focus traverses ancestors and descendants separately. A shared prerequisite does not pull siblings into focus. References can be cyclic. Their radial distances use an undirected petgraph view while the rendered edges retain direction and context.
- Topological order, readiness, active blockers and duration-weighted critical paths are independent of layout. Independent tasks may appear in a different valid order than in the previous sorted queue. Missing estimates or a truncated snapshot suppress the critical path.
- The Dagre adapter maps dense node IDs and ordered endpoint pairs to card origins and complete polyline routes. The adapter keeps intermediate waypoints intact and attaches the endpoints to facing card edges so steep routes clear adjacent cards. The longest-path ranker uses horizontal flow on desktop and vertical flow on compact screens. Forests skip crossing minimization. Pinning the upper-left alignment avoids variation when Dagre resolves equal-width ties. Cyclic backlink and mixed views retain radial placement.
- A single cached dependency geometry is keyed by topology, card dimensions and orientation. It contains no titles, stable IDs, revisions or completion states. A status edit can reuse positions while updating blockers. Topology changes still trigger a complete layout.
- The existing 500-card display limit applies after cycle resolution. Dagre expands long routes into intermediate nodes. Above 4,096 estimated intermediate nodes, Haru asks for a narrower query before expansion. The guard only affects rendering. Stored dependencies remain intact. Recursive layout runs on a dedicated thread with a 16 MiB stack reservation.

## Release measurements on Apple silicon

Run from the repository root with the locked dependencies.

```sh
cargo run --offline --locked --release -p haru-model --example graph_bench -- 11
```

The comparison used two copies of the same source tree with the old and new graph modules. Each of 15 pairs alternated which executable ran first. The first request for each case had a fresh topology. The repeat column is the median across processes of 11-request medians. Times are wall-clock milliseconds for Rust snapshot generation, including traversal and layout, excluding database reads, serialization and rendering. Other builds were running on the Mac, so treat small timing differences cautiously.

| Case | Cards | Edges | Previous fresh | New fresh | Previous repeat | New repeat |
|---|---:|---:|---:|---:|---:|---:|
| Small | 12 | 16 | 0.096 | 3.359 | 0.046 | 0.032 |
| Branches, horizontal | 100 | 192 | 0.460 | 16.180 | 0.372 | 0.365 |
| Branches, vertical | 100 | 192 | 0.469 | 14.822 | 0.343 | 0.303 |
| Chain | 500 | 499 | 2.621 | 71.204 | 2.251 | 1.410 |
| Fan-out | 500 | 499 | 2.757 | 263.522 | 1.670 | 1.379 |
| Independent tasks | 500 | 0 | 0.949 | 18.119 | 0.912 | 1.023 |
| Backlinks from 1,000 rows | 500 | 500 | 4.490 | 2.964 | 4.309 | 3.739 |
| Depth-three focus from 1,000 rows | 7 | 6 | 3.025 | 5.687 | 3.060 | 2.549 |

Median peak resident memory across whole processes rose from 5.89 to 38.30 MiB, measured with macOS wait4. Both versions had zero overlapping cards on these inputs. The 100-card branch case used 576 route points with Dagre and 768 previously. Repeated requests produced identical origins and paths. A separate test regenerated 100 DAGs in both orientations with reversed input order, evicting cached geometry between requests. All 400 layouts were stable and free of card overlaps. An exhaustive comparison found identical conflict sets for all 65,536 four-node directed graphs including self-loops.

Dagre costs more on a fresh graph. Keep this work off the UI thread and reuse geometry for status-only changes. The Mac measurements do not predict iPhone frame rate or memory pressure.

## Native graph controls

Notes, Tasks and Journal share the viewport and navigator. Find searches the current snapshot by title, state or ID. Fit, zoom to selection and the interactive minimap operate in world coordinates. A list is available for VoiceOver and accessibility text sizes. Notes pins contribute reference edges and unpinning removes that reference. Private Journal targets retain the existing visibility rules.

Tasks exposes dependency, backlink and combined projections, project scope, direction, depth, relationship and completion filters, and automatic, horizontal or vertical layout. The navigator reads order, ready tasks and critical path directly from the Rust snapshot. A task can be assigned a prerequisite via drag and drop or the searchable picker. Both issue the same revision-checked command. Conflict resolution, removal, completion, reopening, focus and opening the original item remain available. Results and picker choices are scoped to the bounded projection. Filtering can omit a candidate.

The model tests cover pinned references, private targets, traversal, critical path, overlapping cycles, cycle exclusions before truncation, dense routes, deterministic placement, both orientations and card overlap. See docs/doodle.md for hardware rendering measurements and limitations.
