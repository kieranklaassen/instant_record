# instant_record-toolchain

The compilers [InstantRecord](https://github.com/kieranklaassen/instant_record) builds Rails apps with: Spinel, Roundhouse, SQLite's amalgamation and the packages of the web build. The WASI SDK is not in it: `instant_record` fetches its release archive once, by SHA-256.

`instant_record` finds the gem by itself and refuses one whose digest it is not pinned to. `toolchain.json` lists the files. The gem of no platform holds no tools. [LICENSES.md](LICENSES.md) has the licences.
