# One phone, several people: what the demo app corrected

Date: 2026-12-13. Plan: `docs/plans/2026-12-13-0858-feat-iphone-demo-app-plan.md`.

## What was believed and was wrong

- **A reset leaves an app that syncs again.** The server's reset empties one person's rows. In a browser the next poll starts over. On the phone a pass does a poll or a bootstrap and never both, and nothing asked for the next one, so the list stayed empty until a tap. The host now asks itself when a pass or an event ends with `bootstrap=needed`.
- **A new database may always be swapped for a prebuilt one.** After a reset it looks new and is not: it holds what the app keeps for itself and writes that belong to nobody. `Client.reset?` tells the two apart.
- **A refresh returns when a pass has ended.** It returned at the end of the pass that was already out, which had asked as the person before, and for less. `refresh()` waits for a pass that began after it was called.
- **Writes are sent before the session changes.** They were tried, and the session changed whatever came of it. The reset then deleted what was left, with no notice. The change has to stop while `status.pending` is above zero.
- **What the app shows of someone goes with their rows.** Notices of refused writes and what was typed in a form are not rows. Both were still there for the next person. Look for anything the host itself keeps when the asker changes.
- **A `URLSession` drops a header set by hand when it follows a redirect.** It sends it on, to another server too. `CredentialsStayHome` takes it off.

## The compiler reads `sync_window` as text

`sync_window limit: PAGE_SIZE` works in Rails and leaves the window out of the compiled app without a word: the tracer takes a number written in place and nothing else. The phone then asks for no older messages. The Rails tests passed, and only the tests against a compiled host failed. Write the number there, and look in the manifest (`sync_window`) when a window seems to be missing.

## How to check

- `demo/test/integration/native_demos_test.rb` runs the compiled library against Rails. It is skipped without `INSTANT_RECORD_NATIVE_HOST`, and the suite is green then too.
- A screen that says a write waits changes what a UI test can wait for. Wait for words only the state you mean shows.
