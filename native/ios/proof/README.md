# Proof

Scripted scenarios of InstantRecord's iOS apps, run in the simulator. What came of each is in [docs/ios/proof.md](../../../docs/ios/proof.md), which a run writes and nobody edits.

```sh
bundle exec rake native:prove:list            # the scenarios
bundle exec rake native:prove                 # all of them
bundle exec rake "native:prove[hybrid mac]"   # some
bundle exec rake native:prove:table           # write the table again, running nothing
```

You need a Mac with Xcode. A scenario marked "needs the toolchain" also needs a toolchain file, as [compiled/README.md](../../../compiled/README.md) describes: `INSTANT_RECORD_TOOLCHAIN`, or `compiled/toolchain.env`. Without one it does not run, and the table says so.

## What a run does

1. Copies a kept Rails app (`apps/shop`, `apps/standalone`) to `tmp/proof`, with a SQLite database of its own.
2. Runs `instant_record:ios` there, as a developer would. The app's UI tests lie in its folder already, since the project lists the Swift files it finds.
3. Compiles what the scenario needs, once for each state of the sources. Only one compile runs at a time on a Mac (`lockf` on `/tmp/ir-compile.lock`, or `PROOF_LOCK`).
4. Makes a simulator, starts Puma on a free port, and runs `xcodebuild test`.
5. Records each test method, and deletes the simulator and stops the server, also when it fails or is interrupted. `tmp/proof/runs` and `tmp/proof/logs` keep Xcode's results.

A failed check is run once. It is not tried again until it passes.

## A scenario

`lib/scenarios.rb` lists them. A check is a test method, and its name is what the table says. `support/Support.swift` is copied beside every app's tests. A test that needs something from outside the simulator asks for it by a file in a folder the runner watches (`ask("server-down")`), and `lib/errands.rb` does it: stop or start the server, publish a release, damage an installed one, read the app's files.

The Ruby screens of `hybrid`, `gallery` and `mac` are asked of the server (`HTTPEngine`), because those apps link no library. The other scenarios link the compiled library.

A broken release is one whose WebAssembly was replaced by text before it was signed. The app's digests and signature are right, so only its trial can refuse it.

The Mac app is started and its first request is looked for in the server's log. Nothing is tapped: a UI test on a Mac needs a permission a script should not ask for.

## Known to fail

Two checks fail on the commit in the table, and are left failing:

- **A release in use that never opens is rolled back.** Its WebAssembly was damaged after its trial. The page is still the release's after five launches. The cause was read in the code and not traced on the device: the page script reports from `index.html` before the WebAssembly starts, and `HybridTab.receive` counts that as the release having opened (`HybridSite.saw`).
- **A confirmed delete and a cancelled one.** A tap on the bar's Delete about a second after a form's redirect asked nothing, in two runs of three. The same tap six seconds later, tried once by hand, asked. The cause is not known.

## On an iPhone

```sh
TEAM=ABCDE12345 DEVICE=<udid> BUNDLE_PREFIX=com.you.proof bundle exec rake "native:prove[compiled standalone]"
```

`compiled` is the one scenario that asks nothing of the Mac while it runs, with most of `standalone`. Others do not run there and say so. **This option has not been used**: it was written from Xcode's documented settings, and no device was signed for.

## Settings

| Name | Default | |
|---|---|---|
| `PROOF_SIMULATOR` | `instant-record-proof` | what simulators are named by |
| `PROOF_LOCK` | `/tmp/ir-compile.lock` | held while compiling |
| `BUNDLE_PREFIX` | `com.example.proof` | of the apps' bundle identifiers |
| `TEAM`, `DEVICE` | | a development team and an attached iPhone |
