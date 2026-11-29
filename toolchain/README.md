# instant_record-toolchain

The compilers [InstantRecord](https://github.com/kieranklaassen/instant_record) builds Rails apps with: Spinel, Roundhouse, SQLite's amalgamation and the packages of the web build, for one platform. The WASI SDK is not in it: `instant_record` fetches its release archive once, by SHA-256.

`instant_record` fetches this archive at the first compile and refuses one it is not pinned to. `toolchain.json` lists the files. [LICENSES.md](LICENSES.md) has the licences.
