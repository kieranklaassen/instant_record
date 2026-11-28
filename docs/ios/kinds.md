# Kinds of app

Choose when you make one. The kinds share everything, so an app can become another later.

| You want | Generate | Server |
|---|---|---|
| All native, data on the phone alone | `Shop --screen home --standalone` | none |
| All native, synced | `Shop --screen home` | your Rails app |
| Rails pages drawn on the phone, offline, with native bars | `Shop --hybrid --screen home` | your Rails app, for sync |
| Pages that change with each deploy | `Shop --hybrid` | your Rails app, always |

Every one can hold [Ruby screens, SwiftUI views and Rails pages](mixing.md) together, except that `--hybrid` alone has no Ruby on the phone.

## Standalone

```sh
bin/rails generate instant_record:ios Shop --screen home --standalone
```

Your Rails app is where the models and screens are written and tested. The phone has them compiled, and speaks to no server. Give such models no `InstantRecord::Syncable`: a synced model keeps each write for a server that never asks. To sync later, add it and take `syncs: false` out of `ShopApp.swift`.

## How fast

Measured with the compiled demo on an M-series Mac: the library starts in 22 ms, the first page takes 6 ms and those after it 0.3 ms, and a Ruby screen 3 ms. A phone is slower. A web view adds its own start, so the tab on show loads before it is seen.
