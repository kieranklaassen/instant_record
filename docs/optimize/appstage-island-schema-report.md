# Staging a two-model island from a large schema

AppStage used to build Prism nodes for every column before it chose which tables to stage. On the 500-table fixture, a seven-sample baseline profile put the median full stage at 11.22 ms, the schema filter at 8.52 ms and parsing alone at 7.69 ms. Checking syntax without building Ruby nodes took 1.93 ms.

For large ASCII Rails dumps, AppStage can now omit ordinary column declarations for unreachable tables from the input it passes to the AST builder. It keeps the table declarations so the existing filter can still decide which indexes and foreign keys to drop. Prism checks the original source before AppStage uses a shortened copy. A custom declaration ends the scan, and AppStage uses the original input when the scan saves at most a third of the bytes or the file is under 32 KiB.

## Full AppStage.stage measurements

Each row gives nine alternating baseline and candidate pairs on Ruby 3.4.13, Rails 8.1.4.1 and Prism 1.9.0. The times are medians. The last column gives the minimum and maximum percentage reduction across individual pairs.

| Rails schema | Baseline at `2672f761` | Candidate | Median paired reduction | Paired range |
| --- | ---: | ---: | ---: | ---: |
| 20 tables, 9,196 bytes | 2.012 ms | 2.012 ms | 0.0% | −11.2% to 4.6% |
| 500 tables, 226,442 bytes | 10.067 ms | 7.172 ms | 28.5% | 25.0% to 31.2% |
| 240 tables, 99,853 bytes, dumped by Active Record from SQLite | 5.891 ms | 4.113 ms | 29.6% | 25.9% to 31.9% |

The first two fixtures use the demo schema with two foreign keys added. The large fixture adds 480 renamed copies of demo table definitions and one foreign key per copy. The SQLite fixture uses 238 host tables plus the two island tables, with framework tables supplied by staging. All three use the same two-model Rails island. Each pair ran in fresh processes, warming each implementation once before timing 16 full stages on the small schema or four on each large one. The timed entry point includes tracing, copying files, replacing the previous stage and writing the filtered schema. Ruby startup and building a Wasm or native app are outside the measurement.

On the 500-table fixture the filter alone fell from 8.213 ms to 5.274 ms. Adding custom DDL about a quarter of the way through that schema shortened the eligible prefix enough to lose the benefit. Across five such pairs the median full stage was 10.141 ms versus 10.108 ms, and the median filter was 8.115 ms versus 8.361 ms.

The complete staged file tree and manifest matched the baseline in all three fixtures and in 20 differential cases covering schema fallbacks, encodings, missing framework tables, indexes, foreign keys, custom DDL and malformed Ruby. Each source schema was also checked for byte equality after staging.
