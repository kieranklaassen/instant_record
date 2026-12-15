# iOS native JSON parsing and list rendering: what was measured and what was kept

Date: 2026-12-15.
Initial optimization: `1fcbda74` (merged into `main` at `7abfb0f6`; original baseline comparison measured against `a395badd` prior to `e77a7027`).
Follow-up array-capacity fix and refresh: branch `fix/ios-nodeparser-array-capacity-v2`, from `main` at `7abfb0f6`.

## Follow-up verification (`7abfb0f6` vs `fix/ios-nodeparser-array-capacity-v2`)

Measured via `IR_MEASURE=1 swift test --skip-build --filter ListSpeedTests` in `native/ios/InstantRecordNative` (25 turns, 20 warm turns per run, `CLOCK_THREAD_CPUTIME_ID`), 3 baseline runs on `7abfb0f6` vs 3 post-change runs on `fix/ios-nodeparser-array-capacity-v2` (each built with `swift build --build-tests` using matching flags).

| Metric | `7abfb0f6` baseline (3 runs) | Baseline spread | Final (3 runs) | Final spread | Median delta | Notes |
|---|---|---|---|---|---|---|
| `read` | 0.87 ms (`0.86 / 0.87 / 0.88`) | 0.02 ms | **0.86 ms** (`0.86 / 0.86 / 0.87`) | 0.01 ms | **-0.01 ms (-1.1%)** | No regression (within spread) |
| `inbox read` | 2.45 ms (`2.49 / 2.44 / 2.45`) | 0.05 ms | **2.40 ms** (`2.36 / 2.40 / 2.43`) | 0.07 ms | **-0.05 ms (-2.0%)** | No regression (non-overlapping, within spread) |
| `styled read` | 2.86 ms (`2.80 / 2.86 / 2.91`) | 0.11 ms | **2.76 ms** (`2.74 / 2.76 / 2.79`) | 0.05 ms | **-0.10 ms (-3.5%)** | No regression (non-overlapping, within spread) |
| `draw` | 233.79 ms (`227.44 / 237.81 / 233.79`) | 10.37 ms | 230.20 ms (`234.85 / 230.20 / 228.72`) | 6.13 ms | -3.59 ms | Within noise |
| `draw again` | 88.27 ms (`85.41 / 88.27 / 89.42`) | 4.01 ms | 85.83 ms (`88.81 / 85.83 / 84.59`) | 4.22 ms | -2.44 ms | Within noise |
| `inbox draw` | 318.52 ms (`340.62 / 318.52 / 306.42`) | 34.20 ms | 300.06 ms (`297.51 / 308.04 / 300.06`) | 10.53 ms | -18.46 ms | Within noise |
| `inbox draw again` | 103.27 ms (`111.77 / 103.27 / 101.45`) | 10.32 ms | 99.81 ms (`98.19 / 101.67 / 99.81`) | 3.48 ms | -3.46 ms | Within noise |
| `styled draw` | 382.04 ms (`370.04 / 382.04 / 387.04`) | 17.00 ms | 369.57 ms (`373.03 / 366.00 / 369.57`) | 7.03 ms | -12.47 ms | Within noise |
| `styled draw again` | 123.88 ms (`119.61 / 123.88 / 129.55`) | 9.94 ms | 118.58 ms (`118.91 / 117.55 / 118.58`) | 1.36 ms | -5.30 ms | Within noise (parser not in draw loop) |
| `list draw` | 4.51 ms (`7.61 / 4.15 / 4.51`) | 3.46 ms | 4.77 ms (`4.83 / 4.64 / 4.77`) | 0.19 ms | +0.26 ms | Within noise |
| `list draw 1` | 2.26 ms (`3.55 / 2.13 / 2.26`) | 1.42 ms | 2.26 ms (`2.32 / 2.26 / 2.26`) | 0.06 ms | 0.00 ms | Within noise |
| `list draw all` | 2.22 ms (`3.37 / 2.11 / 2.22`) | 1.26 ms | 2.22 ms (`2.26 / 2.22 / 2.21`) | 0.05 ms | 0.00 ms | Within noise |
| `section draw` | 9.47 ms (`10.34 / 7.89 / 9.47`) | 2.45 ms | 8.36 ms (`9.31 / 8.36 / 8.00`) | 1.31 ms | -1.11 ms | Within noise |
| `section draw 1` | 3.94 ms (`4.11 / 3.43 / 3.94`) | 0.68 ms | 3.47 ms (`3.72 / 3.47 / 3.41`) | 0.31 ms | -0.47 ms | Within noise |
| `section draw all` | 3.27 ms (`3.45 / 2.96 / 3.27`) | 0.49 ms | 2.95 ms (`3.20 / 2.95 / 2.93`) | 0.27 ms | -0.32 ms | Within noise |
| `mixed draw` | 323.09 ms (`328.60 / 323.09 / 299.29`) | 29.31 ms | 308.70 ms (`310.29 / 307.27 / 308.70`) | 3.02 ms | -14.39 ms | Within noise |
| `mixed draw 1` | 19.26 ms (`20.03 / 19.26 / 17.65`) | 2.38 ms | 18.29 ms (`18.28 / 18.29 / 18.58`) | 0.30 ms | -0.97 ms | Within noise |
| `mixed draw all` | 100.21 ms (`105.26 / 100.21 / 96.76`) | 8.50 ms | 99.03 ms (`99.03 / 98.80 / 99.22`) | 0.42 ms | -1.18 ms | Within noise |

All three `read` benchmarks match or slightly improve on `7abfb0f6` (`read`: `0.86 ms`, `inbox read`: `2.40 ms`, `styled read`: `2.76 ms`), confirming that eliminating upfront `512`-slot array over-allocation preserves the entire `1fcbda74` parse speedup (~42%–56% faster than pre-optimization `a395badd`, where `read` was `1.49 ms`, `inbox read` `5.49 ms`, and `styled read` `4.83 ms`). None of the 15 `draw` benchmarks run `NodeParser.parseNodeArray()` inside their timed loops; their small shifts reflect normal SwiftUI/macOS variance.

## Evidence quality

- Confirmed by direct 3-vs-3 measurement on `7abfb0f6` vs `fix/ios-nodeparser-array-capacity-v2` (all 6 runs completed cleanly in 46.7–51.5 s each).
- No holdout workload was configured, so selection and confirmation share `ListSpeedTests`.
- Correctness verified on `fix/ios-nodeparser-array-capacity-v2`:
  - `swift build -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors` (pass, 0 warnings)
  - `swift test -Xswiftc -strict-concurrency=complete` (1,072 tests, 0 failures, 11 skipped; `InstantRecordNative` and `NodeTests.swift` compiled with 0 warnings, while pre-existing Swift 6 concurrency warnings remain in untouched `ReleasesTests.swift` and `ReleaseStagesTests.swift`)
  - `xcodebuild build -scheme InstantRecordNative -destination 'generic/platform=iOS Simulator' OTHER_SWIFT_FLAGS='-strict-concurrency=complete -warnings-as-errors'` (`BUILD SUCCEEDED`)
  - `IR_MEASURE=1 swift test --skip-build --filter ListSpeedTests` (6 tests, 0 failures across all 3 baseline and 3 post-change runs)
- Scope boundary respected: `FastListClassification.swift`, `Release*.swift`, and auth/session files were untouched.

## What was kept

1. **Zero-copy `NodeParser` hot-path helpers, unrolled 1–3 key dict decoding, and 3-entry `Node.sameDict` (`1fcbda74` — `NodeParser.swift`, `NodeParserStrings.swift`, `NodeParserValues.swift`, `Node.swift`, `NodeTests.swift`).**
   - CPU sampling of `ListSpeedTests` showed that calling non-mutating instance methods (`matchesUInt64`, `matchesUInt32`, `matchesUInt16`, `lookupCached`, `matchField`) from mutating methods on `struct NodeParser` caused Swift to copy and destroy `NodeParser` (retaining and releasing its 3 backing arrays) on every canonical field match and cache probe, alongside `UnsafeRawPointer.loadUnaligned` `memcpy` and `FixedWidthInteger.littleEndian` witness calls.
   - Replaced non-mutating `matchesUInt64/32/16` with `static func matches(_:count:at:_:)` using `StaticString` + `memcmp`, added a combined `,"action":"","params":` canonical fast path for row nodes, made `matchField` `static`, and made `lookupCached` `mutating` while checking `offset`/`length` before loading cached values in `stringCache` and `propsCache`.
   - Replaced `bytesEqual` with `memcmp(a, b, count) == 0`, added `"inbox"`, `"member"`, `"thread"`, `"letter"`, and `"archive"` to `internToken`, and unrolled 1-, 2-, and 3-entry `parseStringDict` without the `insertIfAbsent` closure while preserving first-wins duplicate-key semantics.
   - Added a zero-hash 3-entry fast path to `Node.sameDict` covering 3-key `row.params` and 3-prop text nodes during `Node.==` and row equality checks.

2. **Bounded `NodeParser.parseNodeArray()` allocation (`fix/ios-nodeparser-array-capacity-v2` — `NodeParserValues.swift`, `NodeParser.swift`, `NodeTests.swift`).**
   - `1fcbda74` preallocated `min(512, max(4, (count - index) >> 8))` (`Node` stride 96 bytes; up to 512 requested slots, rounded by Swift's allocator to 682 slots / ~65 KB) on every `"list"`, `"section"`, and depth-1 `"stack"` using remaining bytes across the entire document. That caused sectioned `list` wrappers (`[section, section]`) and small leading `section`s before large sibling sections to allocate and retain large `[Node]` buffers for 1–3 elements.
   - Replaced the `parentKind` / remaining-byte heuristic with a single-child fast path (returning `[first]` with capacity 1 for single-element arrays such as `screen`, `navigation`, and 1-row sections) and `reserveCapacity(4)` with standard Swift geometric growth for 2+ elements, removing the unused `parentKind` parameter and per-array kind comparisons.
   - Retained capacity is now bounded proportionally to element count for every container shape (capacity `0` for empty arrays, `1` for 1-child arrays, `4` for 2–4 child arrays including sectioned lists and small sections, and `<= 512` for 250-row flat containers) with no regression on `read`, `inbox read`, and `styled read`.

## What was tried and dropped

| Experiment | Forecast | Measured | Why dropped |
|---|---|---|---|
| Exp 1 (`perf/ios-render-and-parse-speed`): Convert `NodeParser` to `final class`, drop SWAR scan, use `String(unsafeUninitializedCapacity:)` | -35% to -55% on read metrics | `read` 1.81 ms, `inbox read` 5.86 ms, `styled read` 6.37 ms (1 run, regressed +21% to +32%) | Class property access introduces dynamic exclusivity checks (`swift_beginAccess/endAccess`) inside tight byte loops, removing SWAR adds per-byte subscript calls, and `String(unsafeUninitializedCapacity:)` closure overhead is slower than stdlib `String(decoding:as:)`. |
| Exp 3 (`perf/ios-render-and-parse-speed`): Precompile `ParsedStyle.TextPrefixSpec` and `ColorToken`, precompute 11 `RenderTheme` fonts, zero-hash row props, and fold pure-`Text` opacity into `foregroundStyle(color.opacity(alpha))` | -5% to -15% on `styled draw`, -8% to -20% on `styled draw again` | `styled draw` 384.57 / 435.71 / 433.89 ms (`least` 350.59–374.63 vs kept 349.61–350.53); `styled draw again` 118.41 / 126.64 / 121.50 ms (3 runs) | Folding opacity into `Color.secondary.opacity(0.9)` creates an `OpacityColor` wrapper during SwiftUI text resolution and the extra container scan offsets the ~2–5 ms CPU savings from precompiled styles (<1.5% of total `styled draw` time, inside the spread). |
| Follow-up alternative (considered, not adopted): First-child-guided `count - index` reservation on `"list"`/`"section"` with post-parse shrink | Preserve 512-slot upfront allocation on large flat sections | Superseded by 1-child fast path + geometric growth (`read` 0.86 ms, `inbox read` 2.40 ms, `styled read` 2.76 ms) | Because `count - index` includes all subsequent sibling sections in the JSON, upfront reservation on `"section"` still transiently allocates and frees large buffers for every small leading section, whereas geometric growth from 4 adds only 7 reallocs (~48 KB total move) on 500-row lists with no measured slowdown and no transient waste. |

## Remaining opportunity

CPU sampling of `testFiveHundredStyledInboxRows` shows that ~97% of `styled draw` now sits inside SwiftUI/AttributeGraph/CoreText/AppKit/DesignLibrary (`AttributeGraph` 19.4%, `Text`/`CoreText` 14.5%, Swift generic metadata 7.3%, `Layout` 6.7%, `NavigationLink`/`Button` 6.6%, `DisplayList`/`CoreAnimation` 5.1%, `Accessibility` 4.0%), while all `InstantRecordNative` Swift code accounts for <3% of `styled draw` and ~9% of `styled draw again`. Further gains on `styled draw` would require reducing SwiftUI view/modifier count per row rather than optimizing Swift CPU helpers.

## Run accounting

- Stopping reason: `parseNodeArray()` memory over-allocation fixed with bounded capacity across all container shapes, zero parse-speed regression confirmed across 3-vs-3 runs, and report refreshed to current commits and full verification results.
- Initial optimization experiments: 3 (`1` kept, `2` reverted). Follow-up fix: 1 implementation verified directly against `7abfb0f6` (`3` baseline runs vs `3` post-change runs).
- Judge cost: $0 (hard metrics only).
