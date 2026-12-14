# The demo

Install Ruby 3.3.3, Node and npm, PostgreSQL and the [compiler toolchain](../../compiled/README.md#install-the-toolchain).
`bundle exec rake toolchain:setup` makes the toolchain ready.

```sh
bundle install && bundle exec rake test
cd demo
bundle install
bin/rails db:prepare
bin/rails test
SYNC_ENDPOINT=http://localhost:3000/instant_record ruby ../compiled/pipeline/build.rb
bin/dev
```

The gem's tests need no server: they run on in-memory SQLite. The demo's need a running PostgreSQL, and `bin/rails test` first builds the Inbox bundle with npm (`npm ci` when `node_modules` is missing, which leaves the lockfile alone).

Open http://localhost:5173/ for the compiled demo. Rails serves sync on port 3000.

Things to try:

- **Instant writes** — create an issue; it appears immediately with a `pending` badge that flips to `synced`.
- **Two clients** — open http://127.0.0.1:5173/ too (different origin = separate local database). Changes propagate between windows through the server. A fresh client catches up automatically.
- **Shared inbox** — Open `/email` as Maya, who shares Support with Theo and Billing with Jo. Reply offline in Support and reconnect to see it arrive for Theo. Each persona and inbox has a separate SQLite snapshot, outbox and sync cursor. The public persona picker is for fictional mail.
- **Infinite scroll** — `/slack` seeds thousands of messages in `#general`, but a fresh client only syncs the newest 50 per conversation. Scroll to the top and older pages stream in; messages arriving mid-read update the page without a reload or a scroll jump.
- **Offline** — stop the Rails server, create issues (they stay `pending`), reload the tab (still there), restart the server and watch them drain.
- **Sessions and permissions** — open `/auth`, sign in as Ada, Ben or Cleo, and watch which notes this browser holds. Sign out and they leave it. "Ask the sync server for everything" shows what a browser with that cookie can get by asking directly.
- **Rejection** — create an issue titled `reject me`. It appears optimistically, the server refuses it, and it disappears on reconcile.
- **On an iPhone** — Todo, Chat, Assistant, Auth and the Inbox as an app whose screens are Ruby, with no web view. Ship v2 and Console open the website: [native/ios/README.md](../../native/ios/README.md#the-demo-app).
