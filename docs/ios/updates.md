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

## Two databases

A release keeps its records in the web view's storage, and the compiled library in the phone's SQLite. Both sync with your server, so each sees the other's changes when there is a network. Without one, a Ruby screen does not see what a release's page wrote, and the other way round. The first release waits until the library's writes have been sent, and has fetched its records before it is used. In an app that mixes Ruby screens and device pages over the same records, weigh that before turning releases on. An app with no server cannot use them, and one that changes account draws with its library until it is opened again, so leave releases out of an app with several accounts.

When an App Store build catches up with a release, the release stays in use until what it has waiting is sent, and the library draws from the launch after.

## Apple's rules

Apple lets an app run web code in its web view, if that does not change what the app is for. Read the current App Review Guidelines before you rely on it. This page is not advice on them.
