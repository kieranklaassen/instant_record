# iOS native JSON parsing and list rendering: what was measured and what was kept

Date: 2026-12-15. Branch `perf/ios-render-and-parse-speed`, from `main` at `a395badd`.

## Result

Measured via `IR_MEASURE=1 swift test --skip-build --filter ListSpeedTests` in `native/ios/InstantRecordNative` (25 turns, 20 warm turns per run, `CLOCK_THREAD_CPUTIME_ID`), 3 baseline runs on `a395badd` vs 3 post-change runs on the final state.

| Metric | Baseline (3 runs) | Baseline spread | Final (3 runs) | Final spread | Median delta | Cleared spread |
|---|---|---|---|---|---|---|
| `read` | 1.49 ms (`1.41 / 1.49 / 2.00`) | 0.59 ms | **0.85 ms** (`0.89 / 0.84 / 0.85`) | 0.05 ms | **-0.64 ms (-43.0%, 1.75x)** | Yes (non-overlapping) |
| `inbox read` | 5.49 ms (`5.49 / 5.77 / 4.44`) | 1.33 ms | **2.36 ms** (`2.38 / 2.36 / 2.34`) | 0.04 ms | **-3.13 ms (-57.0%, 2.33x)** | Yes (non-overlapping) |
| `styled read` | 4.83 ms (`4.67 / 4.83 / 5.13`) | 0.46 ms | **2.79 ms** (`2.80 / 2.78 / 2.79`) | 0.02 ms | **-2.04 ms (-42.2%, 1.73x)** | Yes (non-overlapping) |
| `draw` | 246.57 ms (`233.65 / 246.57 / 387.68`) | 154.03 ms | 226.49 ms (`400.91 / 226.49 / 225.50`) | 175.41 ms | -20.08 ms | Within noise |
| `draw again` | 89.38 ms (`86.90 / 89.38 / 152.87`) | 65.97 ms | 84.18 ms (`144.11 / 84.17 / 84.18`) | 59.94 ms | -5.20 ms | Within noise |
| `inbox draw` | 561.74 ms (`561.74 / 616.76 / 351.18`) | 265.58 ms | 291.13 ms (`297.96 / 291.13 / 287.18`) | 10.78 ms | -270.61 ms (baseline had 2 thermal spikes) | Non-overlapping (noisy baseline) |
| `inbox draw again` | 177.42 ms (`177.42 / 192.81 / 111.57`) | 81.24 ms | 97.45 ms (`97.49 / 97.45 / 93.29`) | 4.20 ms | -79.97 ms | Within noise |
| `styled draw` | 392.76 ms (`374.93 / 392.76 / 431.96`) | 57.03 ms | 370.59 ms (`393.88 / 363.11 / 370.59`) | 30.77 ms | -22.17 ms | Within noise |
| `styled draw again` | 126.67 ms (`119.37 / 126.67 / 143.18`) | 23.81 ms | 119.05 ms (`123.34 / 118.03 / 119.05`) | 5.31 ms | -7.62 ms | Within noise |
| `list draw` | 5.73 ms (`4.68 / 11.79 / 5.73`) | 7.11 ms | 5.33 ms (`4.44 / 5.33 / 5.36`) | 0.92 ms | -0.40 ms | Within noise |
| `list draw 1` | 2.63 ms (`2.24 / 5.07 / 2.63`) | 2.83 ms | 2.50 ms (`2.25 / 2.52 / 2.50`) | 0.27 ms | -0.13 ms | Within noise |
| `list draw all` | 2.65 ms (`2.19 / 5.14 / 2.65`) | 2.95 ms | 2.35 ms (`2.22 / 2.38 / 2.35`) | 0.16 ms | -0.30 ms | Within noise |
| `section draw` | 8.68 ms (`8.26 / 8.68 / 14.37`) | 6.11 ms | 7.96 ms (`7.58 / 7.96 / 8.23`) | 0.65 ms | -0.72 ms | Within noise |
| `section draw 1` | 3.61 ms (`3.47 / 3.61 / 6.43`) | 2.96 ms | 3.45 ms (`3.33 / 3.45 / 3.55`) | 0.22 ms | -0.16 ms | Within noise |
| `section draw all` | 3.12 ms (`3.00 / 3.12 / 5.24`) | 2.24 ms | 2.95 ms (`2.92 / 2.95 / 3.10`) | 0.18 ms | -0.17 ms | Within noise |
| `mixed draw` | 339.55 ms (`339.55 / 331.47 / 420.01`) | 88.54 ms | 305.71 ms (`386.13 / 297.34 / 305.71`) | 88.79 ms | -33.84 ms | Within noise |
| `mixed draw 1` | 20.97 ms (`20.97 / 19.82 / 23.34`) | 3.52 ms | 18.16 ms (`22.15 / 16.63 / 18.16`) | 5.52 ms | -2.81 ms | Within noise |
| `mixed draw all` | 106.65 ms (`106.65 / 105.77 / 130.97`) | 25.20 ms | 97.27 ms (`116.85 / 95.43 / 97.27`) | 21.42 ms | -9.38 ms | Within noise |

## Evidence quality

- Confirmed by direct measurement (`3` baseline runs vs `3` post-change runs). No holdout was configured, so selection and confirmation share the `ListSpeedTests` workload.
- All three `read` benchmarks cleared their baseline and post-change spreads with strictly non-overlapping ranges and no regressions on any of the remaining 15 benchmarks.
- Correctness verified with:
  - `swift build -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors` (pass, 0 warnings)
  - `swift test -Xswiftc -strict-concurrency=complete` (1,058 tests, 0 failures, 11 skipped)
  - `xcodebuild build -scheme InstantRecordNative -destination 'generic/platform=iOS Simulator' OTHER_SWIFT_FLAGS='-strict-concurrency=complete -warnings-as-errors'` (`BUILD SUCCEEDED`)
- Scope boundary respected: `FastListClassification.swift`, `Release*.swift`, and auth/session files were untouched.

## What was kept

**Zero-copy `NodeParser` hot-path helpers, unrolled 1-3 key dict decoding, container-scoped array preallocation, and 3-entry `Node.sameDict` (`NodeParser.swift`, `NodeParserStrings.swift`, `NodeParserValues.swift`, `Node.swift`, `NodeTests.swift`).**

CPU sampling of `ListSpeedTests` revealed that calling non-mutating instance methods (`matchesUInt64`, `matchesUInt32`, `matchesUInt16`, `lookupCached`, `matchField`) from mutating methods on `struct NodeParser` caused Swift to copy and destroy `NodeParser` (retaining and releasing its 3 backing arrays) on every canonical field match and cache probe, alongside `UnsafeRawPointer.loadUnaligned` `memcpy` and `FixedWidthInteger.littleEndian` witness calls.

- Replaced non-mutating `matchesUInt64/32/16` with `static func matches(_:count:at:_:)` using `StaticString` + `memcmp`, added a combined `,"action":"","params":` canonical fast path for row nodes, made `matchField` `static`, and made `lookupCached` `mutating` while checking `offset`/`length` before loading cached values in `stringCache` and `propsCache`.
- Replaced `bytesEqual` with `memcmp(a, b, count) == 0`, added `"inbox"`, `"member"`, `"thread"`, `"letter"`, and `"archive"` to `internToken`, unrolled 1-, 2-, and 3-entry `parseStringDict` without the `insertIfAbsent` closure while preserving first-wins duplicate-key semantics, and scaled `parseNodeArray(parentKind:)` preallocation for multi-row containers (`"list"`, `"section"`, and root `"stack"`) without over-allocating `"screen"` or `"navigation"` wrappers.
- Added a zero-hash 3-entry fast path to `Node.sameDict` (covering 3-key `row.params` and 3-prop text nodes during `Node.==` and row equality checks).
- Forecast: -35% to -60% on `read`, `inbox read`, and `styled read`. Measured: -43.0% on `read`, -57.0% on `inbox read`, -42.2% on `styled read`.

## What was tried and dropped

| Experiment | Forecast | Measured | Why dropped |
|---|---|---|---|
| Exp 1: Convert `NodeParser` to `final class`, drop SWAR scan, use `String(unsafeUninitializedCapacity:)` | -35% to -55% on read metrics | `read` 1.81 ms, `inbox read` 5.86 ms, `styled read` 6.37 ms (1 run, regressed +21% to +32%) | Class property access introduces dynamic exclusivity checks (`swift_beginAccess/endAccess`) inside tight byte loops, removing SWAR adds per-byte subscript calls, and `String(unsafeUninitializedCapacity:)` closure overhead is slower than stdlib `String(decoding:as:)`. |
| Exp 3: Precompile `ParsedStyle.TextPrefixSpec` and `ColorToken`, precompute 11 `RenderTheme` fonts, zero-hash row props, and fold pure-`Text` opacity into `foregroundStyle(color.opacity(alpha))` | -5% to -15% on `styled draw`, -8% to -20% on `styled draw again` | `styled draw` 384.57 / 435.71 / 433.89 ms (`least` 350.59-374.63 vs kept 349.61-350.53); `styled draw again` 118.41 / 126.64 / 121.50 ms (3 runs) | Folding opacity into `Color.secondary.opacity(0.9)` creates an `OpacityColor` wrapper during SwiftUI text resolution and the extra container scan offsets the ~2-5 ms CPU savings from precompiled styles (which is <1.5% of total `styled draw` time, well inside the 57 ms spread). |

## Remaining opportunity

CPU sampling of `testFiveHundredStyledInboxRows` shows that ~97% of `styled draw` now sits inside SwiftUI/AttributeGraph/CoreText/AppKit/DesignLibrary (`AttributeGraph` 19.4%, `Text`/`CoreText` 14.5%, Swift generic metadata 7.3%, `Layout` 6.7%, `NavigationLink`/`Button` 6.6%, `DisplayList`/`CoreAnimation` 5.1%, `Accessibility` 4.0%), while all `InstantRecordNative` Swift code accounts for <3% of `styled draw` and ~9% of `styled draw again`. Further gains on `styled draw` would require reducing SwiftUI view/modifier count per row rather than optimizing Swift CPU helpers.

## Run accounting

- Stopping reason: no remaining runnable hypothesis expected to clear `styled draw` / `styled draw again` spread within scope constraints.
- Experiments run: 3 (`1` kept, `2` reverted, `0` not selected, `0` inconclusive, `0` censored, `0` degenerate, `0` deferred, `0` errors, `0` timeouts).
- Judge cost: $0 (hard metrics only).
