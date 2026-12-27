# iOS native `Props.decode`: direct Swift `Decoder` optimization

Date: 2026-12-27.
Base commit: `2cf0e8e8`.
Target: `Props.decode<T: Decodable>(_ type: T.Type)` in `native/ios/InstantRecordNative/Sources/InstantRecordNative/TypedContracts.swift` (backed by `PropsDecoder.swift` and `PropsDecoderContainers.swift`).

## Overall result (baseline `2cf0e8e8` vs final)

Measured in release mode (`-O`, `CLOCK_THREAD_CPUTIME_ID` for single-thread workloads and monotonic wall time for concurrent decode, 5 warmup turns + 15 measured turns per run, `QOS_CLASS_USER_INTERACTIVE`) across 5 interleaved baseline-vs-final pairs on both the selection workload (small 2,000x + medium 25-item 400x + large 50-message 150x) and an independent holdout workload (35-row analytics report with 3-level nesting, `UUID`, `URL`, `Date`, `Int64`, `UInt`, `Float`, `Double`, optionals, and scalar lists, 200x), plus concurrent decoding (200x parallel medium payloads).

| Workload / Metric | Baseline `2cf0e8e8` (5 runs, median) | Baseline spread | Final (5 runs, median) | Final spread | Median delta | Speedup |
|---|---|---|---|---|---|---|
| Selection `decode_ms` (primary) | **139.504 ms** (`133.827 / 140.459 / 134.050 / 139.666 / 139.504`, mean `137.501 ms`) | 6.633 ms | **29.825 ms** (`29.825 / 32.776 / 29.315 / 32.493 / 29.481`, mean `30.778 ms`) | 3.462 ms | **-109.679 ms (-78.62%)** | **4.68x** (mean 4.47x) |
| Holdout `decode_ms` (confirmation) | **140.734 ms** (`133.685 / 141.944 / 133.361 / 140.734 / 142.417`, mean `138.428 ms`) | 9.057 ms | **35.057 ms** (`35.057 / 38.427 / 34.529 / 37.972 / 34.531`, mean `36.103 ms`) | 3.898 ms | **-105.676 ms (-75.09%)** | **4.01x** (mean 3.83x) |
| Small payload (`2000x`, diagnostic) | 17.233 ms (`17.069 / 17.398 / 16.920 / 17.233 / 17.237`) | 0.478 ms | **2.906 ms** (`2.906 / 3.168 / 2.850 / 3.208 / 2.815`) | 0.392 ms | -14.327 ms (-83.14%) | **5.93x** (mean 5.74x) |
| Medium payload (`400x`, diagnostic) | 56.816 ms (`54.687 / 56.915 / 55.150 / 57.160 / 56.816`) | 2.473 ms | **12.746 ms** (`12.746 / 13.900 / 12.465 / 13.842 / 12.678`) | 1.435 ms | -44.069 ms (-77.57%) | **4.46x** (mean 4.28x) |
| Large payload (`150x`, diagnostic) | 65.503 ms (`62.236 / 65.564 / 61.484 / 65.543 / 65.503`) | 4.080 ms | **14.196 ms** (`14.196 / 15.657 / 13.987 / 15.547 / 14.035`) | 1.670 ms | -51.307 ms (-78.33%) | **4.61x** (mean 4.36x) |
| Concurrent decode (`200x` parallel, wall ms) | 15.892 ms (`15.705 / 16.248 / 15.780 / 16.261 / 15.892`) | 0.556 ms | **2.165 ms** (`2.114 / 2.186 / 2.165 / 2.175 / 2.144`) | 0.073 ms | -13.727 ms (-86.37%) | **7.34x** (mean 7.41x) |

## Opportunity -> result

| Experiment | Forecast (before implementation) | Measured result | Outcome |
|---|---|---|---|
| Exp 1: Direct lock-free value-type `PropsDecoder` over `Props` (`Keyed`/`Unkeyed`/`SingleValue` containers, inline `PropsPath`, single lazy `path: () -> PropsPath` closure across `decodeValue` and scalar decoders, `Date` via `Moment.date`, `URL`/`UUID`/`Data`/`Decimal`/numeric support, exact `PropsDecodingError` paths) | -55% to -80% on selection `decode_ms`; eliminate `NSLock` contention on concurrent decode | Interleaved 5-vs-5 confirmation against `2cf0e8e8`: selection `139.504 -> 29.825 ms` (-109.679 ms, -78.62%, **4.68x**), holdout `140.734 -> 35.057 ms` (-105.676 ms, -75.09%, **4.01x**), concurrent `15.892 -> 2.165 ms` (-13.727 ms, -86.37%, **7.34x**). Forecast met at the top of the expected range. | **Kept** |
| Exp 2: <=24-byte specialized inline decoders/unkeyed containers, `PathNode` linked paths, direct typed scalar-array loops, and custom ASCII `Int` / IEEE-754 `Double` parsers | -35% to -55% on top of Exp 1 | Did not clear the baseline spread (~12% delta on selection, slight regressions on small payload and concurrent decode) while adding ~720 lines of complexity. | **Inconclusive (dropped)** |

## Evidence quality

- **Spread & confirmation:** The confirmed selection gain (`109.679 ms`) exceeded both the 5% relative comparison threshold (`6.975 ms`) and the recorded baseline spread (`6.633 ms`, over `16.5x` the baseline spread). Every interleaved pair improved by more than `104 ms`.
- **Sample count & confirmation source:** 5 interleaved release-mode runs per side on both selection and holdout workloads (`confirmed_by: measurement`). Unifying the lazy `path: () -> PropsPath` closure across `decodeValue` and the scalar decoders introduced zero hot-path regression (3-vs-3 interleaved check against the prior multi-closure revision: selection `32.359 -> 30.592 ms`, holdout `37.534 -> 36.555 ms`, concurrent `2.220 -> 2.200 ms`).
- **Held-out result and regressions:** The independent holdout workload agreed with selection (`140.734 -> 35.057 ms`, `-75.09%`, `4.01x`, clearing the `9.057 ms` holdout baseline spread by `11.7x`). Per-case regressions: `[]` (all 8 verification cases passed on both baseline and final with identical checksums).
- **Correctness & concurrency verification:**
  - `swift build -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors` (0 warnings, 0 errors)
  - `swift test -Xswiftc -strict-concurrency=complete --filter "TypedContractsTests|PropsDecoderTests|PropsDecoderContainersTests|PropsDecoderCoverageTests|ScreensTests|NodeTests"` (67/67 passed: 12 `TypedContractsTests` + 7 `PropsDecoderTests` + 6 `PropsDecoderContainersTests` + 7 `PropsDecoderCoverageTests` + 8 `ScreensTests` + 27 `NodeTests`; 0 warnings in `TypedContracts.swift`, `PropsDecoder.swift`, `PropsDecoderContainers.swift`, `TypedContractsTests.swift`, `PropsDecoderTests.swift`, `PropsDecoderContainersTests.swift`, and `PropsDecoderCoverageTests.swift`, covering all `Decoder` container types, optional primitive `decodeIfPresent` overloads, concrete/generic single-value and unkeyed primitive overloads, `contains` across non-value maps, scalar-only non-value mismatch guards for `Date`/`URL`/`Decimal` across objects/record lists/scalar lists, all numeric types/overflows/underflows, `Date`/`URL`/`UUID`/`Data`/`Decimal`/enums, nested optionals, valid-scalar `typeMismatch`, fallback wire types, missing keys, and exact `PropsDecodingError` paths)
  - All public APIs (`Props.jsonObject()`, `Props.decode(_:)`, `PropsDecodingError`, `NativeProps`, `NativeAction`, `NativePropsState`, `TypedActions`, `NativeWire`, `Screens.register`) preserved intact.

## Remaining opportunity

Experiment 2 showed that combining <=24-byte specialized decoders, direct typed scalar-array loops, and custom ASCII `Int`/`Double` parsing moved total selection time by only ~12% while adding ~720 lines of complexity. The remaining ~30 ms sits primarily in immutable `Props` `Dictionary<String, Props.Value>` hash lookups (`Screens.swift`), Swift stdlib `KeyedDecodingContainer` boxing, and `Moment.date` (`Moment.swift`). Further substantial reductions would require changing `Props`'s backing storage representation or bypassing Swift `Codable` container synthesis.

## Run accounting

- Stopping reason: `no_runnable_hypothesis_left` (no remaining mutable-scope hypothesis expected to clear the `6.633 ms` baseline spread).
- Experiments run: 2 (`Kept: 1`, `Inconclusive: 1`, `Reverted: 0`, `Not selected: 0`, `Censored: 0`, `Degenerate: 0`, `Deferred: 0`, `Errors: 0`, `Timeouts: 0`).
- Judge cost: $0 (hard metrics only).
