# AppKit Board viewport

This historical comparison predates the [native Tasks window](TASK_BOARD_WINDOW.md).

## Rendering and interaction

On macOS, BoardRoot owns the Board. An NSScrollView mounts visible columns and each populated column has a second NSScrollView. Its document estimates the offsets of unvisited cards, measures the visible run synchronously and retains a task anchor, offset and expanded properties across column eviction. Each tile composites a shape layer with an explicit shadow path and an AppKit card. Drawing, hit testing and accessibility use the same measured frames.

The Mac Board uses native views for headers, grouped lanes, cards, inline capture, hidden columns, display settings, drag previews, menus and property editors. This version used NSViewRepresentable for mounting Board and settings. The subsequent window migration removed both adapters. There is no alternate Mac card or scrolling implementation. The phone retains its own view hierarchy. Commands that open shared app tools still use those tools.

The Board keeps the existing column and card dimensions. Native popovers, date picking, submenu navigation and settings controls differ in appearance. Paired screenshots cover the dense section layout. They cannot establish parity for every grouping, language, accessibility option or transient editor.

## Measurement

This comparison uses the [previous interaction routing build](TASK_BOARD_ROUTING.md) as baseline. Both runners used the same optimized Swift flags, Rust library and frozen List implementation to isolate Board changes from parallel List work. Each pair used a copy of the same locally seeded database. Each process began in List, with no mounted or prepared Board. The window measured 1020 × 730 pt, with a closed inspector, eight sections, all 14 display options, multilingual notes, tags, dates, duration, priority and effort. Every seventh task was completed. Board includes completed tasks and List omits them.

Cold results are medians of three fresh processes. Data includes schedule lookup and projection. The clock starts at selection of the new model layout. It excludes startup, quiescence, input delivery and physical scanout. The two runners alternated launch order. To reproduce, export the two runner paths as `HARU_DENSE_BASELINE` and `HARU_DENSE_RUNNER` and run the following from the repository root.

```sh
HARU_DENSE_COMPLETED_EVERY=7 HARU_DENSE_LAUNCHES=3 HARU_DENSE_SWITCH=10 \
  HARU_DENSE_CAPTURE=1 scripts/bench-task-switches.sh 10000 1000
```

## Footer experiment

In an instrumented debug build, drawing the creation label directly increased first-opening memory by about 100 MiB. Skipping only the text draw left an 11.4 MiB increase. Omitting the footer from accessibility, using a literal date, and disabling the shape layer separately left the large increase intact. The extra memory appeared during the transaction flush. Rendering the label through a small flipped NSImage instead gave a 12.8 MiB increase. These are individual diagnostic samples. The label remains accessible and keeps its timestamp tooltip. The image belongs to the visible card, and is invalidated when the card is configured again.

## Large backing stores

After converting headers and backgrounds to AppKit, a diagnostic run grew by 122.2 MiB on first display. Suppressing card drawing alone still showed 109.5 MiB. Suppressing the full-size root and column drawing together while retaining card and button drawing reduced growth to 10.9 MiB. The shipped code uses solid layer backgrounds, a separate heading layer and a dashed marker layer. These tests identify the rendering paths associated with the increase. They do not identify the allocator.

On warm returns Board checks the task and catalog revisions, filters, day, view identity, settings, environment and bounds. Edits and drag previews can still trigger layout. The scroll test checks for native cards with nonempty accessibility frames immediately after the first flush and rejects embedded hosting views inside the scroller.

## Intermediate results

The first fully native version with direct background drawing missed all six cold targets. After moving the large fills to layers, five of six cold openings and all 360 warm switches met budget. A concurrent change to shared task drawing then gave the cards and header controls explicit bitmap backing. That version passed all six cold openings and 344 of 360 warm switches. It exposed an unnecessary redraw of every idle card during editor cleanup. The final run below includes the bitmap backing and avoids invalidating cards with no editor when hiding Board. The machine was shared with other builds and load varied between tests.

The benchmark's foreground completion check failed once on the intermediate bitmap build and passed five repeats on that same binary. The failure left no diagnostic identifying its cause. The synthetic drag tests use the registered destination methods for reordering and cross-section transfers. They do not simulate a whole desktop mouse drag.

## Verification

All 16 workflow checks passed on the combined workspace. The Tasks phone target passed type-checking. The optimized runner passed eight Board checks covering opening, completion, status, context and accessibility menus, drag registration, two-axis scrolling, and settings including the inline composer, lanes and hidden columns. Reorder preview and commit and cross-section transfer passed in a separate debug runner. The Rust archive produced linker warnings about macOS 27.3 objects against a 27.2 link target.

The eight separate 10,000-task control runs inherited the sidebar setting and showed a wider Board. The scroll test found 12 native cards on first flush. Cold openings ranged from 41.41 to 53.45 ms, with six of eight below 50 ms. These runs have no paired baseline. The paired measurements below hold the sidebar open in both versions.

## Results

All times in milliseconds. Three fresh launches per build per size. Each pair uses the same seeded database. Cold time includes the first layout, display and transaction flush after setting Board. Idle Board preparation is disabled. The test verifies the projection cache is empty and the Board contains the expected total number of cards. Physical scanout and input delivery are outside the timing.

| Tasks | Completed | First Board before | First Board after | After range | Data after |
|---:|---:|---:|---:|---:|---:|
| 10,000 | 1,429 | 70.92 | 41.65 | 36.35–42.06 | 2.56 |
| 1,000 | 143 | 85.40 | 38.89 | 38.06–56.13 | 0.33 |

Each direction has 30 warm switches per build and size. The p50 figures are medians of the three launch medians. Maxima and counts use all observed switches.

| Tasks | Switch | Before p50 | After p50 | Before max | After max | Under 16 ms before → after |
|---:|---|---:|---:|---:|---:|---:|
| 10,000 | List → Board | 3.63 | 3.57 | 5.89 | 5.69 | 30 → 30 |
| 10,000 | Board → Matrix | 4.02 | 4.43 | 8.86 | 6.41 | 30 → 30 |
| 10,000 | Matrix → List | 5.69 | 5.53 | 10.68 | 9.80 | 30 → 30 |
| 10,000 | List → Matrix | 4.45 | 4.38 | 7.14 | 6.59 | 30 → 30 |
| 10,000 | Matrix → Board | 3.93 | 3.86 | 7.65 | 5.70 | 30 → 30 |
| 10,000 | Board → List | 5.33 | 5.10 | 8.17 | 9.84 | 30 → 30 |
| 1,000 | List → Board | 5.57 | 3.78 | 7.34 | 6.82 | 30 → 30 |
| 1,000 | Board → Matrix | 6.30 | 4.17 | 11.12 | 7.09 | 30 → 30 |
| 1,000 | Matrix → List | 8.15 | 6.10 | 9.29 | 15.01 | 30 → 30 |
| 1,000 | List → Matrix | 6.28 | 4.61 | 7.21 | 8.87 | 30 → 30 |
| 1,000 | Matrix → Board | 6.08 | 3.98 | 7.41 | 11.78 | 30 → 30 |
| 1,000 | Board → List | 8.08 | 5.99 | 9.81 | 9.41 | 30 → 30 |

Of 360 warm switches, 360 were below 16 ms before and 360 after. All twelve processes released their hosts and models.

Byte-identical PNG pairs included 6/6 List, 6/6 Matrix and 0/6 Board. At most 0.293% of Board pixels differed by more than two levels in any RGB channel.

## Budget checks

10,000 tasks. First openings in launch order were 51.03, 101.52, 70.92 ms before and 36.35, 41.65, 42.06 ms after. 3 of three new launches finished under 50 ms.

1,000 tasks. First openings in launch order were 50.78, 91.12, 85.4 ms before and 38.06, 38.89, 56.13 ms after. 2 of three new launches finished under 50 ms.

