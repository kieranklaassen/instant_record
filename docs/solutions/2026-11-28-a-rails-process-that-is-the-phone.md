# A Rails process that is the phone

Date: 2026-11-28. From the development engine (`lib/instant_record/native/dev`, `docs/plans/2026-11-28-1350-feat-native-dev-engine-plan.md`). Seen on macOS arm64 with Rails 8.1 and the iOS 27.2 simulator.

## What was believed and was wrong

- **Rebuilding a replica and putting the outbox back is the recovery to copy.** It is the browser's, for a database that has drifted. The bridge's `export_outbox` copies eight columns: `release_at` and `rollback_payload` are not among them, so a held write goes out at once and cannot be taken back. It also answers with no rows when it cannot read them. An app with no server loses its rows. The development engine copies every table on the columns both schemas have. The browser's path was not changed.
- **Replacing the database configuration is enough to keep a process from the server's database.** A class that says `connects_to` connects again each time it is loaded again, which moved Active Record off the open replica at the first save. One that calls `establish_connection` with an address never asks the configuration. `OnlyReplicas` stands in the connection handler itself.
- **A new `AppHost` draw clears what a tap met with.** `draw` clears an error only if it was a draw's. While developing, a redraw clears the others.
- **A save that does not parse is one file's matter.** Checking only the files just saved let a good save of another file unload everything, and sync stopped with it.

## What holds now

- `EntryBuilder.bridge` runs under CRuby as it is (`lib/instant_record/native/dev/bridge.rb`). Six named slots (`in`, `out`, `notify`, `reads`, `request`, `response`) and `InstantRecord::Host.read_channel` and `write_channel` are all the shared bridge asks for (the dev bridge overrides only `handle_request` and `routes` to delegate to `Dev::Pages`). A change to the shared bridge is in the compiled app and in the development engine.
- The class bodies decide the runtime (`server_only`, `client_only`), so `browser?` must be set between loading the app's `config/application.rb` and calling `initialize!` (`lib/instant_record/native/dev/boot.rb`).
- A library given a file with no `schema_version` in its sync metadata runs every migration after its baseline on it. Whatever makes such a file writes that key (`Dev::Replica#build`) and `compiled_models` (`Dev::Runtime#settle_models`).
- A request header a web page cannot leave out (`Origin`, `Sec-Fetch-*`) is a better test than one it cannot send, and the raw `Host` is what stops DNS rebinding (`lib/instant_record/native/dev/doors.rb`): `request.host` believes `X-Forwarded-Host`.
- With a Puma of three threads, two app launches within the stream's 25 seconds leave none for a sync.

## When this applies

Before running an app's client code in a process of its own, and before moving a replica to another schema.
