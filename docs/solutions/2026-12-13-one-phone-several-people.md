# One phone, several people: what the demo app corrected

Date: 2026-12-13. Plan: `docs/plans/2026-12-13-0858-feat-iphone-demo-app-plan.md`.

## What was believed and was wrong

- **A reset leaves an app that syncs again.** The server's reset empties one person's rows. In a browser the next poll starts over. On the phone a pass does a poll or a bootstrap and never both, and nothing asked for the next one, so the list stayed empty until a tap. The host now asks itself when a pass or an event ends with `bootstrap=needed`.
- **A new database may always be swapped for a prebuilt one.** After a reset it looks new and is not: it holds what the app keeps for itself and writes that belong to nobody. `Client.reset?` tells the two apart.
- **A refresh returns when a pass has ended.** It returned at the end of the pass that was already out, which had asked as the person before, and for less. `refresh()` waits for a pass that began after it was called.
- **Writes are sent before the session changes.** They were tried, and the session changed whatever came of it. The reset then deleted what was left, with no notice. The change has to stop while `status.pending` is above zero.
- **What the app shows of someone goes with their rows.** Notices of refused writes and what was typed in a form are not rows. Both were still there for the next person. Look for anything the host itself keeps when the asker changes.
- **A `URLSession` drops a header set by hand when it follows a redirect.** It sends it on, to another server too. `CredentialsStayHome` takes it off.

## The compiler reads `sync_window` statically unless asked through Rails

Originally `sync_window limit: PAGE_SIZE` worked in Rails and silently dropped the window in a compiled app because the tracer only accepted an inline integer literal, leaving the phone asking for no older messages while CRuby tests still passed.

Now `ReachabilityTracer::FileVisitor#extract_sync_window` (`lib/instant_record/compiler/reachability_tracer/file_visitor.rb`) accepts either an integer literal or a constant assigned a literal in the same file (such as `PAGE_SIZE = 50` in `demo/app/models/message.rb`), and `AppStage.stage` (`lib/instant_record/compiler/app_stage.rb`) raises a `BuildError` instead of silently omitting an unreadable `sync_window` unless `sync_windows:` is supplied from the loaded app (as `bin/rails instant_record:compile` does). Keep `sync_window` limits to a literal or same-file constant for standalone builds, and inspect the build manifest's `sync_window` entries when a window behaves unexpectedly.

## How to check

- `demo/test/integration/native_demos_test.rb` runs the compiled library against Rails. It is skipped without `INSTANT_RECORD_NATIVE_HOST`, and the suite is green then too.
- A screen that says a write waits changes what a UI test can wait for. Wait for words only the state you mean shows.
