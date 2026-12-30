# Phase 13 · Physical device validation

31 December 2026 · Tasks, Notes and Journal

The physical iPhone 17 connected over Wi-Fi. The signed [display fixtures](../../tests/ux/DisplayAudit.swift) were the same isolated builds used in [Phase 12](NATIVE_EDITOR_VIEWPORT.md). Each uses a fresh container and 1,000 synthetic records. Production code, user libraries and the installed product apps are outside the test.

## Measurement scope

Power Profiler records separate 19-second launches including startup, fixture creation, scrolling, selection, opening and laying out text, editing and saving, and decoding a JPEG. Drain is a device-wide estimate during each interval. These short, mixed workloads cannot establish per-app battery life or a stable product ranking. Process subsystem impact values are unitless scores. Each average uses nonmissing samples weighted by their reported durations.

## iPhone results on battery

Each app exited successfully. The test apps were removed after capture and the final inventory contained no audit apps. Instruments reported numeric drain samples throughout each sampled interval. The table shows the duration-weighted drain rate in percent per hour and the process impact scores. Parentheses give the summed duration of available samples in seconds. Samples can extend beyond the nominal recording interval.

| Workload | Whole phone (%/h) | CPU impact | Display impact | GPU impact |
| --- | ---: | ---: | ---: | ---: |
| Tasks | 14.89 (20.60) | 4.131 (19.03) | 1.106 (19.03) | 0.377 (18.55) |
| Notes | 14.94 (20.62) | 3.786 (19.03) | 1.150 (19.03) | 0.420 (18.55) |
| Journal | 13.97 (20.84) | 2.638 (19.03) | 1.155 (19.03) | 0.465 (18.55) |

The following p95 times in milliseconds were recorded during profiling. All apps completed 300 samples per scroll pass and 24 samples per other operation. The display link reached both requested rates with zero intervals above 1.5 times the median. All six scroll preparation times exceeded the 5 ms target. Callback cadence alone does not establish GPU presentation.

| App | Scroll 60 Hz | Scroll 120 Hz | Selection | Open and layout | Edit and save | JPEG |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Tasks | 6.747 | 5.913 | 21.533 | 30.400 | 27.172 | 25.641 |
| Notes | 8.255 | 5.739 | 18.244 | 28.417 | 25.693 | 25.856 |
| Journal | 10.115 | 7.891 | 30.219 | 35.472 | 36.190 | 24.879 |

## Tablet simulator

No physical iPad was available. The separate iPad Pro 13-inch (M5) simulator completed both 300-sample scroll passes and 24 samples per other operation in each fixture. Both passes ran at 60 Hz, with no callback gap over 1.5 times the median. All temporary simulator apps were removed. These p95 times in milliseconds describe simulator execution only.

| App | Scroll pass 1 | Scroll pass 2 | Selection | Open and layout | Edit and save | JPEG |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Tasks | 3.007 | 2.996 | 8.232 | 14.882 | 12.387 | 10.427 |
| Notes | 2.552 | 2.744 | 7.246 | 8.455 | 11.628 | 10.844 |
| Journal | 4.248 | 4.652 | 13.671 | 20.535 | 13.979 | 11.006 |
