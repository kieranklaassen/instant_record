# Testing and diagnosing

## Your app

A model, a controller and a screen are ordinary Ruby: test them as you do now. On the server side nothing is different.

## Before you ship

```sh
bin/rails instant_record:doctor            # the toolchain, what cannot be compiled, the schema lock
bin/rails instant_record:schema:verify     # every older schema, with writes queued under it, up to now
bin/rails instant_record:dev:parity        # each Ruby screen under CRuby and compiled
```

`schema:verify` needs no toolchain and belongs in CI. `doctor` needs the [compilers](../../compiled/README.md#install-the-toolchain) to be there, and does not fetch them.

## That the runtimes agree

In this repository, with the demo's models:

```sh
bundle exec rake instant_record:verify_parity     # the same scenarios on CRuby, WebAssembly and the native library
bundle exec rake instant_record:chaos SEEDS=20    # several clients, a bad network, and the same rows in the end
```

They run what was compiled before, and CRuby alone where nothing was. `REQUIRE_COMPILED=1` makes that a failure, and `BUILD=1` compiles first.

## A fault in the browser

Open the page with `?irtrace=1`, or call `window.__spinel.trace.enable()`. Every call into the WebAssembly module is then recorded, with personal data replaced. `window.__spinel.trace.download()` saves it as `.irtrace`, and this plays it again on your machine:

```sh
bundle exec rake instant_record:replay -- fault.irtrace --stop-on-fault
```

Look through a trace before you give it to anyone: what is personal is decided by the columns' names.

`window.__spinel` also has `lastFault`, `circuit` and `notifications`. After a fatal fault, or three in a row of one call, the page stops calling the module until it is loaded again or `resetCircuit()` is called.

## When something is wrong

| You see | Look at |
|---|---|
| `Unknown migration version "8.1"` | Rails 8.1 is needed |
| "The toolchain is not published yet" | [installing the compilers](../../compiled/README.md#install-the-toolchain) |
| A compile stops | `instant_record:doctor` names the file and line |
| A write stays `pending` | `InstantRecord.pending_count`, the browser's network tab, and `config.authenticate_request` |
| A write vanished | [write status](write-status.md), `InstantRecord.sync_notices`, and `InstantRecord::Client.quarantined_mutations` for one set aside |
| A row does not reach another client | it may be [written around the models](conflicts.md), or [not theirs to see](security.md) |
| Writes slow down with many tabs open | [scaling the stream](sync.md#scaling-the-sse-stream) |
| A page is out of date after a deploy | [release detection](../../compiled/README.md#ship-on-a-rails-deploy) |
