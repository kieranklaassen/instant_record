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

Keep `config/native_release.key` out of git: whoever holds it can change your app's pages. Give the public half to the app, in `ShopApp.swift`:

```swift
let releases = Releases(source: server.appending(path: "native_release"), key: "the public key", built: 20261128120000)
```

`built` is the number of the release the app's own library matches, so that an older one never replaces it.

## Making one

```sh
bin/rails instant_record:compile
bin/rails instant_record:release       # writes public/native_release
```

Deploy, and serve `release.json` with `Cache-Control: no-cache`. Each app looks when it is opened or comes to the front. Files it has already are not fetched again.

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
