# Getting started

You need a Mac with Xcode, and a Rails app with InstantRecord.

## With Rails pages

This needs no compiler toolchain.

```sh
bin/rails generate instant_record:ios Shop --hybrid
```

It writes `config/native.yml`. List at least two tabs there, then put the bar in your layout:

```erb
<head><%= native_head %></head>
<body><%= native_tabs %><div class="native-top"></div>
```

Start Rails, then build and open the app:

```sh
bin/rails server
cd native/ios/Shop
xcodebuild -project Shop.xcodeproj -scheme Shop -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath build build
xcrun simctl boot "iPhone 17"
xcrun simctl install booted build/Build/Products/Debug-iphonesimulator/Shop.app
xcrun simctl launch booted com.example.Shop
```

Launch with `-server https://shop.example.com` to use another server.

## With Ruby screens

This needs the toolchain in [compiled/README.md](../../compiled/README.md).

```sh
bin/rails generate instant_record:ios Shop --screen catalog
bin/rails "instant_record:native[iphonesimulator]"
```

## With both

```sh
bin/rails generate instant_record:ios Shop --hybrid --screen catalog
bin/rails "instant_record:native[iphonesimulator]"
```

`--screen` names the first Ruby screen. The generated app lists every screen in `app/screens` at that moment as one a route may open, in `RubyScreens.swift`.

## After adding a file

Run the generator again with the same options and `--force` after adding a Ruby screen or a Swift file. It writes the Xcode project and `RubyScreens.swift` again. It never writes over `ShopApp.swift`, which is yours.

## In another language

The gem says a few things itself: that there is no network, how many changes wait, that one was refused. It says them in English, and looks each up in the app's own strings first. Put them in a folder of the language beside the app's Swift files, and write the project again:

```
/* native/ios/Shop/Shop/nl.lproj/Localizable.strings */
"Offline. Changes will send when you are back." = "Geen internet. Wat je doet, wordt later verstuurd.";
"1 change waiting to send" = "1 wijziging wordt nog verstuurd";
"%lld changes waiting to send" = "%lld wijzigingen worden nog verstuurd";
"Could not sync: %@ answered %lld" = "Bijwerken lukt nu niet.";
```

The app's Info.plist names the language too, in `CFBundleLocalizations`, or iOS keeps to English. An app that speaks one language, whatever the phone is set to, names it there as `CFBundleDevelopmentRegion` as well. The project takes it from there, for Xcode writes the project's own over it.

## While developing

```sh
bin/rails instant_record:dev
```

It starts Rails (or uses the server that answers on `PORT`, 3000) and, beside it, the development engine: your Ruby screens, models and device pages under CRuby on the Mac, over a SQLite database of its own for each app on each simulator. Open the debug app. It finds the engine through your server when it launches and uses it in place of the compiled library, with no flag. Without one it uses the library. A release build holds none of it.

Save a file in `app` and what is on show is drawn again, with the screens you pushed and what is typed kept. A mistake is shown over the screen, with its file and line, until the next good save. The terminal says how long each took. In a simulator on an M-series Mac that other work kept busy, a Ruby screen's edit was on the screen in 221 ms (the median of 21, 332 ms at most).

Offline, queued writes, refused writes and notices are the gem's own client code, as in the compiled app. Type `o` and Return to simulate having no network, and again to end it. From another terminal: `bin/rails instant_record:dev:offline` and `instant_record:dev:online`. Pages your server draws in the web view are not cut off.

| | |
|---|---|
| `-dev NO` | launch argument: use the library all the same |
| `bin/rails instant_record:dev:parity` | draw each screen under CRuby and in the compiled library, and list where they differ |
| `bin/rails instant_record:dev:reset` | empty the engine's databases, with the writes still queued in them |

- The choice is made at launch. The engine's database and the phone's own are two, and each keeps its queued writes until it is opened again.
- A changed `db/schema.rb` is taken over at once, and the rows stay.
- A real iPhone uses the library: the engine answers only this Mac.
- Each simulator that follows your server's events holds one of its threads. The command gives a Puma it starts 16 (`RAILS_MAX_THREADS`).
- It is for one database. Code that asks another one of yours (`connects_to`) finds empty files there, never your server's data.

An app generated before this: run the generator again for the other files, and in your app's file replace the line that makes the engine.

```swift
#if DEBUG
let engine: Engine = DevelopmentEngine(server: server + "/instant_record", library: LibraryEngine())
#else
let engine: Engine = LibraryEngine()
#endif
```

### Before you ship

CRuby runs Ruby that the compiler refuses or reads otherwise, so compare now and then. Build the library for this Mac, and say what each screen is opened with:

```sh
bin/rails instant_record:native
bin/rails instant_record:dev:parity
```

```yaml
# config/native_samples.yml, through ERB, with your models
product:
  - { id: "<%= Product.first.id %>" }
```

It takes its rows from the replica last used, or from `DATABASE=`. `SCREEN=product` draws one. A screen that is not listed is drawn with no params, and one that shows the time of day differs.

### Who may ask it

The engine listens on 127.0.0.1 and wants a key, which is in a file only you can read. Your server tells the app where that file is, in a local environment, to a local request, and never what is in it. Both refuse whatever a browser adds to a request and any name but a loopback one, and send no CORS headers: no web page can drive it. Its process has no connection to your server's database.

A page the server draws shows its edit after a pull.
