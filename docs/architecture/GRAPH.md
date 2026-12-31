# Relationship graph

The shared Rust snapshot is the source of execution order and geometry for Swift, CLI and MCP. Loro stores task dependencies and references. Coordinates, routes and cycle exclusions stay local.

## Invariants

- Storage checks new dependencies inside the write transaction. After a merge, Haru visits the sorted prerequisite-to-dependent edges with petgraph's iterative DFS. An edge whose source finishes before or with its target is a back edge. Haru reports it as a conflict and excludes it from the effective graph. Deleting an edge can reactivate a previously excluded relation.
- Dependency focus traverses ancestors and descendants separately. A shared prerequisite does not pull siblings into focus. References can be cyclic. Their radial distances use an undirected petgraph view while the rendered edges retain direction and context.
- Topological order, readiness, active blockers and duration-weighted critical paths are independent of layout. Independent tasks may appear in a different valid order than in the previous sorted queue. Missing estimates or a truncated snapshot suppress the critical path.
- The Dagre adapter maps dense node IDs and ordered endpoint pairs to card origins and complete polyline routes. The adapter keeps intermediate waypoints intact and attaches the endpoints to facing card edges so steep routes clear adjacent cards. The longest-path ranker uses horizontal flow on desktop and vertical flow on compact screens. Forests skip crossing minimization. Pinning the upper-left alignment avoids variation when Dagre resolves equal-width ties. Cyclic backlink and mixed views retain radial placement.
- A single cached dependency geometry is keyed by topology, card dimensions and orientation. It contains no titles, stable IDs, revisions or completion states. A status edit can reuse positions while updating blockers. Topology changes still trigger a complete layout.
- The existing 500-card display limit applies after cycle resolution. Dagre expands long routes into intermediate nodes. Above 4,096 estimated intermediate nodes, Haru asks for a narrower query before expansion. The guard only affects rendering. Stored dependencies remain intact. Recursive layout runs on a dedicated thread with a 16 MiB stack reservation.

## Cold layout optimization and hardware checks

The adapter computes sink distances in reverse topological order and counts intermediate nodes before allocating a Dagre graph. Uniform isolated cards, a spanning chain and one root feeding every other card have direct solutions. Other flat dependency graphs run Dagre normalization, ordering, positioning and route recovery in place. This assumes unlabelled, unit-length dependencies with no compound nodes. Revisit the shortcut if that contract changes.

The regression test `optimized_geometry_matches_full_dagre` compares both orientations with the full library pipeline including Haru's card ports. A separate comparison against the previous release executable produced byte-identical serialized snapshots for 110 graphs in both orientations and for the 500-card, 600-edge SceneBench fixture.

### Paired release runs on the M5 Pro

Each column shows medians in milliseconds across 11 fresh processes per build, alternating which version ran first. Each process ran the eight graph_bench cases with 11 repeats per case. The baseline here is the full Dagre adapter rebuilt alongside the optimized version. System load differed from the earlier measurements below.

| Case | Previous cold | Optimized cold | Previous repeat | Optimized repeat |
|---|---:|---:|---:|---:|
| Small | 1.123 | 0.927 | 0.024 | 0.023 |
| Horizontal branches | 9.691 | 8.492 | 0.255 | 0.252 |
| Vertical branches | 9.718 | 7.801 | 0.224 | 0.254 |
| Chain | 30.828 | 1.185 | 1.116 | 1.063 |
| Fan-out | 35.360 | 1.040 | 0.986 | 0.988 |
| Independent tasks | 9.469 | 0.815 | 0.632 | 0.659 |
| Backlinks | 2.408 | 2.501 | 2.372 | 2.396 |
| Depth-three focus | 2.355 | 2.042 | 1.934 | 1.890 |

Median whole-process peak RSS from macOS wait4 fell from 41.59 to 14.42 MiB. Every run reported zero overlapping cards. Backlinks use the unchanged radial layout. Snapshot timings exclude storage, serialization and presentation.

### Historical Doodle Metal run

SceneBench loaded the regenerated Rust layout on both devices. Each row includes 180 GPU samples in a 360 × 420 pt viewport. The phone ran through Xcode. The Mac ran the signed desktop harness. Both tests use precomputed geometry and exclude cold layout.

| Device | Activity | Updates/s | Interval p50 / p95 ms | GPU p95 ms |
|---|---|---:|---:|---:|
| M5 Pro | DAG navigation 25% | 58.4 | 16.629 / 37.458 | 0.254 |
| M5 Pro | DAG selection 100% | 45.2 | 0.796 / 48.725 | 0.064 |
| iPhone | DAG navigation 25% | 60.0 | 16.658 / 17.224 | 0.666 |
| iPhone | DAG selection 100% | 60.0 | 16.687 / 17.393 | 0.727 |

Mac intervals measure completion callbacks, which can arrive in bursts. Selection still misses the 16.7 ms frame budget. GPU timings alone cannot explain the stalls. See docs/canvas.md for the renderer and measurement method.

## Original Dagre integration measurements on Apple silicon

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

The model tests cover pinned references, private targets, traversal, critical path, overlapping cycles, cycle exclusions before truncation, dense routes, deterministic placement, both orientations and card overlap. See docs/canvas.md for hardware rendering measurements and limitations.
