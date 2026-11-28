# Licences of what instant_record-toolchain redistributes

Read on 2026-11-28 from the checkouts and packages themselves. This is a record of what was found, not legal advice.

| Part | Licence | Where its text is |
|---|---|---|
| Spinel `7c56323d2` (programs, runtime, packages, builtins) | MIT, Yukihiro Matsumoto | `licenses/spinel/LICENSE` |
| Prism, in Spinel's programs | MIT | `licenses/spinel/prism-LICENSE.md` |
| RBS, in Spinel's programs | Ruby's or BSD-2-Clause | `licenses/spinel/rbs-COPYING`, `rbs-BSDL` |
| Packages of Spinel taken from Ruby's standard library | Ruby's or BSD-2-Clause, some MIT | their own folder in `spinel/packages`, where they carry one |
| Roundhouse `b937108ce` | MIT or Apache-2.0 | `licenses/roundhouse` |
| 125 crates in the Roundhouse binary | MIT, Apache-2.0, BSD-2-Clause, BSL-1.0, Unicode-3.0, Zlib, 0BSD, Unlicense; no copyleft licence | `licenses/roundhouse-crates.txt` |
| SQLite amalgamation 3.54.1 | public domain (SQLite's blessing) | top of `sqlite/sqlite3.c` |
| Vite, Rolldown and what they bundle | MIT and others listed by them | `web/node_modules/vite/LICENSE.md`, `rolldown/LICENSE`, `rolldown/THIRD-PARTY-LICENSE` |
| Lightning CSS (`lightningcss`, `lightningcss-darwin-arm64`) | MPL-2.0, unmodified. Source: https://github.com/parcel-bundler/lightningcss | `web/node_modules/lightningcss/LICENSE` |
| detect-libc | Apache-2.0 | its folder |
| source-map-js | BSD-3-Clause | its folder |
| picocolors | ISC | its folder |
| the other npm packages | MIT | their folders |

Not redistributed: the WASI SDK. `instant_record` fetches its project's own release archive (Apache-2.0 with the LLVM exception; wasi-libc is MIT and others). Parts of wasi-libc and compiler-rt are linked into an app's WebAssembly, as they are with any WASI SDK.

Changed before packing: build-machine paths inside the Roundhouse binary are overwritten at the same length, its symbols are stripped, and it is signed again without an identity.

Open points:

- Six crates carry no licence file of their own (named in `roundhouse-crates.txt`). Their licence field is recorded. `ruby-prism-sys` and `ruby-rbs-sys` hold Prism and RBS, whose texts are above.
- `@rolldown/binding-darwin-arm64` carries no licence file. It is Rolldown's binary, under `rolldown/LICENSE`. The crates inside it were not listed one by one.
- Spinel packages without a licence file of their own are taken to be under Spinel's, which was not asked of its authors.
