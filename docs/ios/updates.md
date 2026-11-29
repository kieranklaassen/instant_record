# Updates without an app build

Pages the device draws can change over the air. Your Rails app is compiled to WebAssembly too, which a web view may run. A release is that site, signed. The app takes it, tries it where nobody sees, and uses it from the next page on, with or without a network.

| A change to | Reaches the phone by |
|---|---|
| A server page, `config/native.yml` | a deploy |
| A page drawn on the device | a release |
| A Ruby screen, a SwiftUI view, a capability | an App Store build |

## Setting it up

```sh
bin/rails instant_record:release_key   # once: prints the public key
```

The task adds `config/native_release.key` to `.gitignore`, and to `.dockerignore` if there is one, and `instant_record:ship` refuses while git has it: whoever holds it can change your app's pages. Give the public half to the app, in `ShopApp.swift`:

```swift
let releases = Releases(source: server.appending(path: "native_release"), key: "the public key", built: 20261128120000, channel: "stable")
```

`built` is the number of the release the app's own library matches, so that an older one never replaces it. Start with `0`: `instant_record:ship` fills it in. `channel` is whose releases the app takes. An app that names none takes `release.json`, which is offered to everyone, and cannot be told of a recall.

## Making one

```sh
bin/rails instant_record:compile
bin/rails instant_record:release       # writes public/native_release
```

Deploy, and serve `release.json`, `channels/` and `lists/` with `Cache-Control: no-cache`. Each app looks when it is opened or comes to the front. Files it has already are not fetched again.

This offers it to everyone, in `stable` and in `release.json`. To offer it to some phones first, use `ship`.

## One command

```sh
bin/rails instant_record:ship                  # says what it would do, and does nothing
ACT=1 bin/rails instant_record:ship            # does it
bin/rails instant_record:shipped               # once it has been deployed or uploaded
```

`ship` reads what changed in git since it was last shipped, says for each file how it reaches a phone and why, and takes the slowest of those ways. What it does not know is an App Store build. So is a model, a migration or a route in an app with Ruby screens, since the library is made of it too. Send files of your own another way with `config.instant_record.ship = { "lib/reports/**" => :deploy }` (`:none`, `:deploy`, `:release` or `:build`).

| It decides | With `ACT=1` it | It prints |
|---|---|---|
| a deploy | does nothing | the deploy |
| a release | compiles, and signs a release for `PERCENT=10` of `CHANNEL=stable` | the deploy, and how to offer it to more |
| an App Store build | fills in `built`, builds the library and archives the app | the deploy and the upload |

It never deploys and never uploads. Commit first: what is shipped is recorded by its commit, in `config/instant_record_shipped.json`, which belongs in git. What was made is pending there until `instant_record:shipped`, or `DROP=1 bin/rails instant_record:shipped` if nothing came of it, which recalls a release that was signed. The record is for one app: with several Xcode projects `ship` refuses. The first ship is a build. For an app that is in the App Store already, say so with `KIND=build bin/rails instant_record:shipped`, on the commit it was built from.

A release is refused when its schema is not safe for phones on an older build or with writes queued. `db/instant_record_lock.json` is replayed from every schema there was, through your `upcast_outbox` transforms (`instant_record:schema:lock` writes it, `schema:verify` checks it). Then each schema the record says phones may have is compared with this one. Refused also with an upcaster: a required column that is gone, which an older build cannot store a row without, a new required column with no default, one that became required or no longer is, one of another type, a new or dropped unique index, foreign key or check, and a migration numbered below one phones have. `instant_record:release` asks the same once the record is kept. Make such a change in two steps. A build is not refused, and says what is not safe. Old builds stay in the record. Take one out by hand when your app no longer answers it.

It looks at paths and at what your pages are made of. It does not read the change: a page that calls a capability only a newer app has is a release to it. Nor does it know of code in a gem's own repository until `Gemfile.lock` changes.

## To some phones first

```sh
NUMBER=20261128120000 PERCENT=50 bin/rails instant_record:release:offer
NUMBER=20261128120000 bin/rails instant_record:release:offer                   # to all of stable
NUMBER=20261128120000 CHANNEL=beta bin/rails instant_record:release:offer      # and to beta
NUMBER=20261128120000 bin/rails instant_record:release:recall
bin/rails instant_record:release:renew
```

Deploy `public/native_release` after each. They are static files: nothing knows your phones. Each phone makes a random id, and works out from that and the release's number whether it is among the first. One that was in stays in as the share grows. A smaller share takes a release from nobody. Keep `public/native_release` from one ship to the next: the recalls are in it, and patches are made from it.

A release recalled is left at the next check, when the app is opened or comes to the front. That is written down first, and then what waits in it is sent, for up to about half a minute, and its pages are loaded again, with what was being typed lost. The one before is used, if the phone has it, it is not recalled and the library is not newer, and otherwise the app's library. A phone never takes an older release than one it has used. Writes that could not be sent stay in the web view's storage, and are tried again at each check until they are sent or a release is in use again. After a change of account they are not sent as the new one's. The one before opens the records of the one recalled, so do not recall across a schema change without trying it. A recalled number is never offered again: numbers only rise. One signed before there were channels can be recalled by its number. A phone with an app that names no channel keeps what it has.

A phone fetches a patch, where there is one, for a file of the release it has, and the whole file when the patch is missing or does not give the file's digest. Patches are made against the release last offered in the channel. Changing 2,000 scattered bytes of a 12 MB `app.wasm`, and putting 3 KB in, made a patch of 11 KB. Two compiles of one app were not measured.

### How long an old list can hold a phone

A channel's list is signed, has a sequence a phone never goes back from, and is good for 90 days. A server that replays an old list, or answers with something else or an error, keeps a phone on a recalled release until the date in the newest list the phone has seen. After that date, once the server has answered three times with no list in date, the first of them three days ago or more, the phone leaves the release for its library, and takes none until a list is in date. So:

- Sign the lists again at least every 90 days, with any `ship`, `offer` or `recall`, or with `renew`. If you do not, phones go back to their libraries.
- A phone that gets no byte of an answer cannot tell a hostile network from none. It keeps its release, and no date ends that. A recall reaches it when it is next answered.
- The phone's clock decides. One set ahead leaves a release early. One set back never makes a list older than the newest it has seen.
- Dropping `channel` from your app gives up these rules. Keep it once you use it.

### Knowing how it went

Off, unless you turn it on in both places:

```ruby
config.instant_record.native_outcomes = ->(outcome) { ReleaseOutcome.create!(outcome) }
```

```swift
let releases = Releases(source: …, key: …, built: 0, channel: "stable", outcomes: server.appending(path: "instant_record/native/outcomes"))
```

An outcome is `install`, the random id, `channel`, `number`, `outcome` (`opened`, `refused` or `left`) and `why` in one word (`trial`, `neverOpened`, `recalled` or `stale`). Nothing else is sent: no cookie, no sign-in and no text. Your server sees an address, as with any request. Each is said once, or twice if the answer is lost, and waits for a network. No redirect is followed. Anyone can send one, so decide nothing by it alone, and limit how many you take.

## What keeps it safe

- Only a list your key signed is taken, and each file must have its digest. The signature is checked again each time the app starts.
- A number only rises. An older release is never taken.
- It is opened in a hidden web view first. One that does not start, or does not draw a page, is refused and not tried again. The first must also sync. One that could not be tried, with no network, is tried the next time.
- One that never opens on the phone in three launches is left for the one before.
- A page on show keeps what it has. A page of a release that nobody is typing in may load itself again when a newer one is in use.
- `requires` in a release keeps it from an app too old to run it.

## One database

A release reads and writes the phone's own SQLite file, the one your Ruby screens and the library's pages use. They see the same rows at once, with no network. The library alone syncs that file: a release asks it to, and a queued write keeps its id whichever wrote it. An app with several accounts shows a release's pages of the account that is open, and an app with no server may take releases from wherever they are served.

This is for a release of the same schema as the app's library. The signed list says which schema it has, and the app's library says its own.

How the file is kept whole:

- The library's own SQLite writes it. A release's SQLite, in the web view, only says what its pages hold, for one call into the app at a time.
- For that call it has the file to itself, in a write transaction. The library waits. A page that stops using what it was lent is taken to be gone after 3 seconds, and what it had not handed over is not kept.
- What a call wrote arrives whole or not at all, also when the app is killed.
- A release is tried on a copy.

## A database of its own

A release keeps its records in the web view's storage, and syncs them itself, when it cannot use the phone's: its schema is another, or it or the app was built by a version of this gem that could not. Then each of the two sees the other's changes when there is a network, and not without one. The first such release waits until the library's writes have been sent, and has fetched its records before it is used. An app with no server cannot use one, and an app that changes account draws with its library until it is opened again.

So a release that changes the schema brings back two databases until the next App Store build. In an app that mixes Ruby screens and device pages over the same records, that has several accounts or that has no server, ship a schema change as a build.

When a release goes from a database of its own to the phone's, what waits in it is sent first. A write still queued is carried over with its id, when it is the same person's. When an App Store build makes the schema another than that of a release which used the phone's database, the library draws in its place.

When an App Store build catches up with a release, the library draws from the next launch. One with a database of its own stays in use until what it has waiting is sent.

## Apple's rules

Apple lets an app run web code in its web view, if that does not change what the app is for. Read the current App Review Guidelines before you rely on it. This page is not advice on them.
