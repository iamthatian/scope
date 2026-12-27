# Relationship graph

The shared Rust snapshot is the source of execution order and geometry for Swift, CLI and MCP. Loro stores task dependencies and references. Coordinates, routes and cycle exclusions stay local.

## Invariants

- Storage checks new dependencies inside the write transaction. After a merge, Haru visits the sorted prerequisite-to-dependent edges with petgraph's iterative DFS. An edge whose source finishes before or with its target is a back edge. Haru reports it as a conflict and excludes it from the effective graph. Deleting an edge can reactivate a previously excluded relation.
- Dependency focus traverses ancestors and descendants separately. A shared prerequisite does not pull siblings into focus. References can be cyclic. Their radial distances use an undirected petgraph view while the rendered edges retain direction and context.
- Topological order, readiness, active blockers and duration-weighted critical paths are independent of layout. Independent tasks may appear in a different valid order than in the previous sorted queue. Missing estimates or a truncated snapshot suppress the critical path.
- The Dagre adapter maps dense node IDs and ordered endpoint pairs to card origins and complete polyline routes. The longest-path ranker uses horizontal flow on desktop and vertical flow on compact screens. Forests skip crossing minimization. Cyclic backlink and mixed views retain radial placement.
- A single cached dependency geometry is keyed by topology, card dimensions and orientation. It contains no titles, stable IDs, revisions or completion states. A status edit can reuse positions while updating blockers. Topology changes still trigger a complete layout.
- The existing 500-card display limit applies after cycle resolution. Dagre expands long routes into intermediate nodes. Above 4,096 estimated intermediate nodes, Haru asks for a narrower query before expansion. This is a memory guard, not a limit on stored dependencies. Recursive layout runs on a dedicated thread with a 16 MiB stack reservation.

## Release measurements on Apple silicon

Run from the repository root with the locked dependencies.

```sh
cargo run --offline --locked --release -p haru-model --example graph_bench -- 11
```

The comparison used two copies of the same source tree with the old and new graph modules. Each of 15 pairs alternated which executable ran first. The first request for each case had a fresh topology. The repeat column is the median across processes of 11-request medians. Times are wall-clock milliseconds for Rust snapshot generation, including traversal and layout, excluding database reads, serialization and rendering. Other builds were running on the Mac, so treat small timing differences cautiously.

| Case | Cards | Edges | Previous fresh | New fresh | Previous repeat | New repeat |
|---|---:|---:|---:|---:|---:|---:|
| Small | 12 | 16 | 0.10 | 2.25 | 0.04 | 0.03 |
| Branches, horizontal | 100 | 192 | 0.43 | 16.69 | 0.42 | 0.29 |
| Branches, vertical | 100 | 192 | 0.42 | 18.88 | 0.35 | 0.32 |
| Chain | 500 | 499 | 1.84 | 69.98 | 2.18 | 1.44 |
| Fan-out | 500 | 499 | 1.84 | 94.24 | 1.63 | 1.34 |
| Independent tasks | 500 | 0 | 1.54 | 16.02 | 0.88 | 0.90 |
| Backlinks from 1,000 rows | 500 | 500 | 3.80 | 4.34 | 4.38 | 3.33 |
| Depth-three focus from 1,000 rows | 7 | 6 | 2.47 | 6.13 | 2.54 | 3.05 |

Median peak resident memory across whole processes rose from 5.91 to 38.31 MiB, measured with macOS wait4. Both versions had zero overlapping cards on these inputs. The 100-card branch case used 576 route points with Dagre and 768 previously. Repeated requests produced identical origins and paths. A separate exhaustive comparison found identical conflict sets for all 65,536 four-node directed graphs including self-loops.

Dagre costs more on a fresh graph. Keep this work off the UI thread and reuse geometry for status-only changes. The Mac measurements do not predict iPhone frame rate or memory pressure.
