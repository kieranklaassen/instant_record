# Server-side `sync_window` and plain `sync_shape` read serialization: direct payload routing

Date: 2026-12-30.
Base commit: `9e4a4a08` (rebased from initial optimization base `28a68660`; Ruby gem code between `28a68660` and `9e4a4a08` is identical).
Target: `RecordsController` (`index` for `sync_window` paging, `render_shape` for `sync_shape` `page` and `lookup`), `BootstrapsController` (`serialize_rows` for `sync_shape` bootstrap), `SyncShape`, and `PayloadBatch`.

## Revised-candidate confirmation (`9e4a4a08` vs revised implementation)

Measured after the review-driven refinements (`PayloadBatch.page_payloads` unified fallback, positive-integer `limit` validation, non-mutating `getutc` cursor formatting, and `RecordsController#render_page` deduplication) via `Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)` across 5 interleaved baseline-vs-revised paired runs (60 turns per endpoint after 15 warmup turns, SQLite in-memory with indexed keyset cursors and HLC metadata stamps) on both the selection workload (200-row `sync_window` page, 200-row `sync_shape` page, 200-row `sync_shape` lookup, and 200-row `sync_shape` bootstrap) and an independent holdout workload (150-row multi-type table with nullable strings/integers/booleans/dates/datetimes, partitioned `sync_window` page, search-widened `sync_shape` page, `sync_shape` lookup, and `sync_shape` bootstrap).

| Workload / Metric | Baseline `9e4a4a08` (5 runs, median) | Baseline spread | Revised (5 runs, median) | Revised spread | Median delta | Speedup |
|---|---|---|---|---|---|---|
| Selection `total_cpu_ms` (primary) | **797.277 ms** (`729.626 / 806.850 / 806.325 / 797.277 / 732.430`, mean `774.502 ms`) | 77.224 ms (Phase 1 baseline spread: 134.800 ms) | **276.110 ms** (`276.110 / 301.017 / 283.474 / 274.492 / 250.892`, mean `277.197 ms`) | 50.125 ms | **-521.167 ms (-65.37%)** | **2.89x** (mean 2.79x) |
| Holdout `total_cpu_ms` (confirmation) | **770.975 ms** (`722.627 / 796.605 / 830.056 / 770.975 / 696.753`, mean `763.403 ms`) | 133.303 ms | **346.911 ms** (`346.911 / 349.598 / 354.109 / 319.288 / 315.433`, mean `337.068 ms`) | 38.676 ms | **-424.064 ms (-55.00%)** | **2.22x** (mean 2.26x) |
| Selection `sync_window_page_ms` (200 rows, 60x) | 198.737 ms (`198.737 / 202.349 / 202.924 / 196.920 / 182.507`) | 20.417 ms | **72.539 ms** (`68.768 / 80.140 / 72.539 / 76.098 / 64.681`) | 15.459 ms | -126.198 ms (-63.50%) | **2.74x** |
| Selection `sync_shape_page_ms` (200 rows, 60x) | 201.422 ms (`173.735 / 201.685 / 201.494 / 201.422 / 181.385`) | 27.950 ms | **69.935 ms** (`71.974 / 75.858 / 69.935 / 69.890 / 64.269`) | 11.589 ms | -131.487 ms (-65.28%) | **2.88x** |
| Selection `sync_shape_lookup_ms` (200 rows, 60x) | 196.779 ms (`170.555 / 201.496 / 196.779 / 202.283 / 188.321`) | 31.728 ms | **64.148 ms** (`64.148 / 69.009 / 67.633 / 61.338 / 59.336`) | 9.673 ms | -132.631 ms (-67.40%) | **3.07x** |
| Selection `sync_shape_bootstrap_ms` (200 rows, 60x) | 196.652 ms (`186.599 / 201.320 / 205.128 / 196.652 / 180.217`) | 24.911 ms | **71.220 ms** (`71.220 / 76.010 / 73.367 / 67.166 / 62.606`) | 13.404 ms | -125.432 ms (-63.78%) | **2.76x** |
| `ar_attributes_calls` (diagnostic, per 4-endpoint cycle) | 800 (selection) / 600 (holdout) | 0 | **4** (selection) / **4** (holdout) | 0 | -796 (-99.5%) | 200x fewer |
| `rows_instantiated` (diagnostic, per 4-endpoint cycle) | 802 (selection) / 602 (holdout) | 0 | **4** (selection) / **4** (holdout) | 0 | -798 (-99.5%) | 200.5x fewer |

## Earlier Experiment 1 measurement (`28a68660` vs pre-review-fix `e1bfcd26`)

Initial Experiment 1 confirmation prior to the review-driven `PayloadBatch.page_payloads` / `getutc` / `render_page` / positive-`limit` refinements (5 interleaved paired runs per side, same workloads):

| Workload / Metric | Baseline `28a68660` (5 runs, median) | Baseline spread | Pre-review-fix `e1bfcd26` (5 runs, median) | Candidate spread | Median delta | Speedup |
|---|---|---|---|---|---|---|
| Selection `total_cpu_ms` | 808.805 ms (`808.805 / 706.305 / 777.984 / 837.527 / 863.118`, mean `798.748 ms`) | 156.813 ms | 270.969 ms (`254.910 / 251.299 / 270.969 / 304.734 / 286.931`, mean `273.769 ms`) | 53.435 ms | -537.836 ms (-66.50%) | 2.98x |
| Holdout `total_cpu_ms` | 767.021 ms (`782.038 / 701.166 / 753.259 / 767.021 / 801.431`, mean `760.983 ms`) | 100.265 ms | 344.549 ms (`318.274 / 319.823 / 344.549 / 357.618 / 362.904`, mean `340.634 ms`) | 44.630 ms | -422.472 ms (-55.08%) | 2.23x |

## Opportunity -> result

| Experiment | Forecast (before implementation) | Measured result | Outcome |
|---|---|---|---|
| Exp 1: Route `sync_window` paging and plain unexpanded `sync_shape` bootstrap/page/lookup through unloaded `ActiveRecord::Relation`s using `PayloadBatch.direct_relation?`, `PayloadBatch.direct_payloads`, and `PayloadBatch.page_payloads` before `.to_a`, with override and fallback guards | -420 to -520 ms (-58% to -70%) on selection `total_cpu_ms`; `ar_attributes_calls` 800 -> 4 | Pre-review-fix (`28a68660` vs `e1bfcd26`): selection `808.805 -> 270.969 ms` (`-66.50%`, 2.98x), holdout `767.021 -> 344.549 ms` (`-55.08%`, 2.23x). Revised-candidate confirmation (`9e4a4a08` vs revised): selection `797.277 -> 276.110 ms` (`-521.167 ms`, `-65.37%`, **2.89x**), holdout `770.975 -> 346.911 ms` (`-424.064 ms`, `-55.00%`, **2.22x**), `ar_attributes_calls` `800 -> 4` (`600 -> 4` holdout), `rows_instantiated` `802 -> 4` (`602 -> 4` holdout). Forecast met. | **Kept** |

## Evidence quality

- **Spread & confirmation:** The revised-candidate selection gain (`521.167 ms`) exceeded both the 5% relative comparison threshold (`36.307 ms`) and the recorded Phase 1 baseline spread (`134.800 ms`, clearing spread by **3.87x**). Every interleaved pair improved by at least `453.516 ms` on selection (`[453.516, 505.833, 522.851, 522.785, 481.538]`) and at least `375.716 ms` on holdout (`[375.716, 447.007, 475.947, 451.687, 381.320]`).
- **Sample count & confirmation source:** 5 interleaved paired runs per side on both selection and holdout workloads (`confirmed_by: measurement`).
- **Held-out result and regressions:** The independent holdout workload agreed with selection (`770.975 -> 346.911 ms`, `-55.00%`, `2.22x`). Per-case regressions: `[]` (all 8 selection and 8 holdout parity/count cases passed on both baseline and revised candidate with byte-identical JSON).
- **Correctness checks:** Targeted unit and controller test suites (`test/payload_batch_test.rb`, `test/sync_shape_test.rb`, `test/sync_window_test.rb`, `test/records_controller_test.rb`, `test/bootstraps_controller_test.rb`, `test/bootstrap_test.rb`, `test/fetch_history_test.rb`, `test/sync_scope_test.rb`, `test/authoritative_server_test.rb`) passed with zero failures (`125 runs, 1696 assertions`), including explicit proofs of row-0-only `ActiveRecord::Core#init_with_attributes` instantiation and `ActiveRecord::AttributeMethods#attributes` inspection, single-`SELECT` pre-/post-query fallbacks, positive-integer `limit` validation, non-mutating `getutc` under `ActiveRecord.default_timezone = :local`, empty/single-row/`limit+1` boundaries, non-UTC time zones, `nil` `created_at` on `next_before`, custom `attributes`/`_read_attribute`/`created_at`/aliases, `after_find`/`after_initialize`, STI, virtual attributes, extended relations, custom `InstantRecord.record_payloads` overrides, custom/duck-typed `SyncShape` overrides, `include:` authorization, and HLC stamps.

## Remaining opportunity

Post-Experiment-1 stage attribution on the 200-row selection endpoint (`60` turns, `73.92 ms` per endpoint / `~295.7 ms` across 4 endpoints):
- `PayloadBatch.direct_payloads` Ruby cell loop: `32.99 ms` (`~132.0 ms` across 4 endpoints)
- ActionController + AR query construction: `13.45 ms` (`~53.8 ms` across 4 endpoints)
- SQLite `exec_main_query`: `10.27 ms` (`~41.1 ms` across 4 endpoints)
- `PayloadBatch.stamps` (metadata query + hash): `9.34 ms` (`~37.4 ms` across 4 endpoints)
- `ActiveSupport::JSON.encode`: `7.87 ms` (`~31.5 ms` across 4 endpoints)

Every remaining mutable-scope stage has a total cost strictly smaller than the recorded Phase 1 baseline spread (`134.800 ms`), so no further change within mutable scope can clear the measurement spread without changing the serialization contract.

## Run accounting

- Stopping reason: `no_runnable_hypothesis_left`
- Experiments run: 1 (`Kept: 1`, `Reverted: 0`, `Not selected: 0`, `Inconclusive: 0`, `Censored: 0`, `Degenerate: 0`, `Deferred: 0`, `Errors: 0`, `Timeouts: 0`).
- Judge cost: $0 (hard metrics only).
