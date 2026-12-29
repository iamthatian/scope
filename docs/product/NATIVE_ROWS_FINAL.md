# Native row performance and checks

## Mac Tasks, isolated changes

The comparison starts with the existing bitmap-backed AppKit cells and their graphics-memory fix. The second build changes only hover rendering and entry into inline rename. Keeping the task window, toolbar and sidebar fixed avoids attributing unrelated concurrent work to a row optimization.

The cell now reuses its title bitmap and updates the leading glyphs, chip highlight and hover fill independently. Clicking a title starts a local field editor and tells the table which occurrence to reveal. Commands still see the model's editing target. Programmatic changes still notify observers.

[Paired samples](native-rows-final.csv) come from optimized whole-module builds with 250 fixture tasks. We ran two pairs in before, after, after, before order. Each number below averages the corresponding per-run statistics. Timings include event dispatch, layout, display and transaction flush. The rename test checks editor focus, enters text and cancels after each measurement. These timings exclude typing and persistence.

| Action | Before median, ms | After median, ms | Before p95, ms | After p95, ms |
| --- | ---: | ---: | ---: | ---: |
| Hover, 16 per run | 2.48 | 0.84 | 5.68 | 1.11 |
| Start rename, 6 | 14.60 | 7.88 | 21.41 | 17.90 |
| Toggle selection mode, 8 | 17.35 | 16.03 | 32.88 | 27.77 |
| Extend selection, 8 | 12.03 | 12.21 | 22.64 | 15.38 |

All 16 processes released the test window, model and root view. Sampled macOS graphics footprint including compressed graphics stayed at 0.02 MiB in each phase. This excludes WindowServer and does not measure all GPU memory. Ordinary scroll offset updates went from 116.45 to 116.65 per second over 3,000 points. The p95 callback gap rose from 8.36 to 8.68 ms and mean peak process footprint rose from 64.65 to 67.79 MiB. Selected scrolling went from 117.50 to 118.95 updates per second and the p95 gap fell from 9.35 to 8.38 ms. These are callback measurements on a 120 Hz display. Other builds ran concurrently, so small differences and individual long waits are noisy.

The separate 15-launch event suite covered reorder, selection, direct hits, dense properties, menus, editing, keyboard navigation, folding, completion and viewport edges. Of 18 screenshot pairs, 14 were identical. The four hovered pairs had normalized mean absolute error below 0.00000008. This comparison covers the isolated task cells only.

## Mac command palette and sidebar

The palette test in `tests/ux/TaskEvents.swift` alternates the first and last result 12 times while checking that the search field retains focus. It also verifies filtering, restoring results and Escape. Two runs per build averaged 15.25 → 11.15 ms for the median and 32.22 → 16.59 ms for p95. Mean process peak during this phase rose from 53.21 to 58.98 MiB. The fixture includes the surrounding Tasks window.

The offscreen 500-folder sidebar benchmark used four runs per renderer with 20 selections and 40 scroll steps per run. The median of run medians changed from 3.34 to 2.78 ms for selection and 7.62 to 5.43 ms for scroll steps. The respective p95 statistics changed from 4.80 to 3.36 ms and 11.29 to 8.98 ms.

## Mac Notes and Journal

The [library samples](native-library-samples.csv) cover 250 records per app. Two launches per renderer each included two 128-step list traversals. The table averages all four traversal statistics. Each launch released its host and model.

| Metric | Notes before | Notes after | Journal before | Journal after |
|---|---:|---:|---:|---:|
| Median scroll step, ms | 12.03 | 2.83 | 15.79 | 3.79 |
| p95 scroll step, ms | 16.88 | 5.28 | 22.82 | 5.56 |
| CPU per step, ms | 13.89 | 3.50 | 17.63 | 4.61 |
| Mean peak process footprint, MiB | 45.40 | 43.35 | 39.65 | 38.98 |

Separate footprint samples found IOAccelerator graphics at 16 KiB in both versions of both apps. Dirty Core Animation memory rose from 4,112 to 6,080 KiB in Notes and from 2,576 to 4,176 KiB in Journal. The native Journal cell crops the blank center of the bitmap and stretches a two-pixel strip to retain the timestamp position. This reduced memory compared with an intermediate full-width bitmap.

The checks exercised hover, selection, menus, accessibility, history, reveal and gallery resizing. Notes text and symbol bounds matched the reference in the inspected states. Journal showed small differences in rasterization around edges and glyphs. No end-to-end external drag test was run.
