---
title: Bundle Install Is the Toolchain - Plan
type: feat
date: 2026-11-28
topic: toolchain-gems
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-plan-bootstrap
execution: code
---

# Bundle Install Is the Toolchain - Plan

## Goal Capsule

- **Objective:** A Rails developer compiles an app after `bundle install`, with no compiler built by hand, and two people on one version of the gem compile with the same tools. Before that, they can open a working demo offline without any tool.
- **Means:** A platform gem, `instant_record-toolchain`, pinned by digest in `instant_record` (KTD1, KTD2), and a prebuilt demo archive with a small server (KTD8).
- **Execution profile:** One branch, `feat/toolchain-gems`, commits only. Nothing is pushed or published.
- **Stop conditions:** The gem, installed from its file, cannot compile the Spinel sample.

## Product Contract

### Summary

`compiled/toolchain.env` asks for absolute paths to five things built or unpacked by hand. The gem carries them instead. `toolchain.env` stays as the override.

### Problem Frame

Roundhouse and Spinel are built from source checkouts. Nothing says which build compiled an app, and the first hour with the gem goes to building compilers.

### Requirements

- R1. Rake tasks build a platform gem from an existing toolchain folder, with no path of the build machine in it.
- R2. The gem carries Spinel, Roundhouse, SQLite's amalgamation and the web build's node modules. The WASI SDK is fetched once, by pinned SHA-256, into a cache.
- R3. The toolchain resolves in the order: an explicit file, the gem, a message with one command.
- R4. A toolchain gem whose platform, version or digest is not the pinned one is refused, and the message says why and what to run.
- R5. `instant_record:doctor` reports version, source and digest. It verifies every file of the gem.
- R6. `instant_record:setup` makes the toolchain ready: it names the Gemfile line when the gem is missing, installs a gem file it is given, or builds the gem from a folder it is given, and fetches what is fetched.
- R7. The compiled manifest names the toolchain by version, source and digest, with no path in it.
- R8. A changed toolchain makes a compiled site out of date.
- R9. `instant_record:try` serves a prebuilt demo from a folder, a local archive, or a pinned download, with no toolchain and no network, and opens a browser.
- R10. Licences of what is redistributed travel with the gem and are recorded in the repository.
- R11. Nothing compiled before this change stops compiling with the same `toolchain.env`.

### Acceptance Examples

- AE1. In an empty directory, with a fresh `GEM_HOME` and no `toolchain.env`, the gem installed from its file compiles `test/native/sample_screen.rb`, whose output equals CRuby's, and compiles the demo.
- AE2. With a corrupted download the fetch fails, names both digests, and leaves nothing in the cache.
- AE3. Offline with no WASI SDK in the cache, a browser build stops before compiling and names the command to run when online.

### Scope Boundaries

- Not here: publishing the gem or the archive, Linux and Intel gems (the tasks take a platform; no machine here can build them), building Spinel or Roundhouse from source.
- `wasm-opt`, Node, npm, a C compiler and Xcode stay the developer's. `RAILS_GEMS` stays what it is: the bundle has those gems.

## Planning Contract

### Key Technical Decisions

- KTD1. **Files in the gem, used in place.** Spinel finds `lib`, `packages` and `builtins` beside its own binary, verified by running a copy elsewhere. `toolchain.json` in the gem lists every file with SHA-256, size and whether it is executable (a umask changes the rest of a mode). The digest is the SHA-256 of that packed list and the pinned downloads. A build checks each listed file's size and executable bit, and hashes `spinel`, `spin` and `roundhouse`; the doctor hashes every file. The gem holds no symlink, which RubyGems warns about: `.bin/vite` is a small file that imports Vite. Files not listed (Vite's `.vite-temp`) are ignored.
- KTD2. **`instant_record` pins the digest.** `lib/instant_record/compiler/toolchain_lock.json` holds the version and one digest per platform. `rake toolchain:pin` writes it. A gem that does not match is refused. A locally built gem is accepted only by pinning it, or with `INSTANT_RECORD_TOOLCHAIN_DIGEST`, which names the one digest to accept instead.
- KTD3. **The WASI SDK is its project's own release archive.** GitHub's release API gives the digests. Measured: 180 MB as released for arm64 macOS; the needed part is 68 MB compressed, the rest of the gem about 50 MB. RubyGems' size limit was not verified. Only the needed members are unpacked.
- KTD4. **Fetched when first needed.** `Toolchain#fetch("WASI_SDK")` fetches for a gem toolchain. `self[]`, which the doctor uses, does not. Native builds never fetch. `INSTANT_RECORD_TOOLCHAIN_OFFLINE=1` forbids it; `INSTANT_RECORD_TOOLCHAIN_MIRROR` names a folder or URL that holds the archive by file name.
- KTD5. **The generated `toolchain.env` would shadow the gem.** The install generator therefore stops writing it. A file counts as absent only when every tool it names still lies under the example's `/path/to/a/working/folder`, or it names none. A file that `INSTANT_RECORD_TOOLCHAIN` names must exist.
- KTD6. **No dependency from `instant_record` on the toolchain gem.** It is unpublished, and a server that does not compile should not install 50 MB. It is one Gemfile line in a group. A lockfile that lists another platform has to resolve too, so a `ruby` platform gem with no files goes with the platform gems and is refused by name (R4).
- KTD7. **Paths are scrubbed with `PathScrubber`, then signed again.** Roundhouse holds 225 paths under the build user's home. On macOS the changed binary gets an ad hoc signature. The toolchain folder is scrubbed too, and `packages/*/build` is left out. The build fails when a packed file still holds either path. `/opt/homebrew` in Spinel's OpenSSL flags is not a person's path and stays. Binaries built under home names of different length differ; the same binaries give the same digest.
- KTD8. **The try server is the standard library's `TCPServer`.** Nothing else is sure to be installed. It binds 127.0.0.1, answers only GET and HEAD for a local Host, and closes the sync path with no answer: a first build answered 503, and the sync client gives up a write after three of those. The archive is a tar of regular files, read with `Gem::Package::TarReader`; any other entry or a path that leaves the folder is refused.
- KTD9. **An env-file toolchain is identified by the tools it names.** Its digest is over Spinel's `bin/spinel`, `bin/spin`, `lib`, `builtins` and packages, Roundhouse, `sqlite3.c`, the SDK's version file and the node modules' lock. What is absent is recorded as absent, since a native build has no SDK. It says what compiled, and is not comparable to a gem's digest; the source says which it is.
- KTD10. **Versions.** The toolchain gem has its own version, `0.1.0`, since its parts change on their own days. `toolchain.json` records the commits of Spinel and Roundhouse and the versions of the SDK, SQLite and Vite.

### High-Level Technical Design

```mermaid
flowchart TB
  A["Toolchain.resolve"] --> B{"INSTANT_RECORD_TOOLCHAIN set"}
  B -->|yes, file exists| E["env toolchain"]
  B -->|yes, missing| X["error naming the file"]
  B -->|no| C{"filled toolchain.env in the app"}
  C -->|yes| E
  C -->|no| D{"toolchain gem in the bundle"}
  D -->|no| M["message: one command"]
  D -->|yes| P{"platform, version, digest pinned"}
  P -->|no| W["refused, with the reason"]
  P -->|yes| G["gem toolchain"]
  G --> F["fetch WASI_SDK: cache, else pinned download"]
```

- KTD11. **`resolve` raises and `find` does not.** Compile, native, mcp and doctor resolve. Replay and the parity tests find, and take a `Toolchain` or a path.
- KTD12. **Cached objects follow the toolchain.** The gem's `CACHE` is a folder per digest, so `libsqlite3.a` of one toolchain is never linked by another. For env files the key gains `sqlite3.c`'s digest and the SDK version.
- KTD13. **Spinel's packed members:** `bin/spinel`, `bin/spin`, `bin/spinel_rbs_extract`, `lib`, `packages` without `build`, `builtins`, `Makefile`, licences. The iOS build reads `Makefile` and the C sources.
- KTD14. **`try` is in the gem**, as a task and as `exe/instant_record_try`, since a person who tries it may have no app.

### Assumptions

- The human is away. The gem name is the brief's. The version, the environment variables and the cache folder (`$XDG_CACHE_HOME/instant_record`, else `~/.cache/instant_record`) are chosen here.
- `setup` edits no Gemfile. It prints the line.

### Risks

- A shared edit with ideas 3, 4 and 5 in `lib/tasks/instant_record.rake`. New tasks go in a new file; that file changes in the toolchain lambdas and the doctor only.

## Implementation Units

### U1. Pinned downloads

- **Goal:** Fetch, verify, unpack once. **Requirements:** R2.
- **Files:** `lib/instant_record/compiler/pinned_archive.rb`, `test/pinned_archive_test.rb`.
- **Approach:** KTD3, KTD4. Stream to a partial file, hash, compare, rename. Unpack to a temporary folder, rename. One lock per digest. Redirects are followed; HTTP is refused unless the host is loopback.
- **Test scenarios:** a good archive from a folder, `file://` and a loopback server; a second call does no request; wrong digest and truncated body leave nothing; offline variable and refused connection name the command; HTTPS to HTTP redirect refused; a cached archive that was altered is fetched again; two processes at once unpack once.

### U2. Resolve and identify

- **Goal:** One resolver, one identity. **Requirements:** R3, R4, R5, R8, R11.
- **Files:** `lib/instant_record/compiler/toolchain.rb`, `toolchain_gem.rb`, `toolchain_lock.json`, `test/toolchain_gem_test.rb`.
- **Test scenarios:** each arm of the diagram; unfilled example ignored; missing platform; wrong version; wrong digest; a file altered in the gem fails the doctor by name; the override digest accepts only that digest; `fetch("WASI_SDK")` fetches and `[]` does not.

### U3. Stamp and wire

- **Goal:** Builds use the resolver; manifest and stamp carry the identity. **Requirements:** R5, R7, R8.
- **Files:** `compiler.rb`, `compiler/wasm_build.rb`, `lib/tasks/instant_record.rake`, `Rakefile`, `lib/instant_record/testing.rb`, `trace/replayer.rb`, install generator, tests of each.
- **Test scenarios:** stubbed build writes `toolchain` in both manifests without a path; changed tool changes `input_digest`; `compile` with nothing prints the one command; doctor prints three fields.

### U4. Build the gem

- **Goal:** Folder in, gem out, twice the same digest. **Requirements:** R1, R10.
- **Files:** `toolchain/instant_record-toolchain.gemspec`, `toolchain/lib/…`, `toolchain/LICENSES.md`, `toolchain/licenses/`, `lib/instant_record/compiler/toolchain_package.rb`, `Rakefile`, `test/toolchain_package_test.rb`.
- **Test scenarios:** a fake folder packs; missing tool named; a home path is scrubbed or refused; the digest is the same from two folders at different paths; licences present; no symlink packed.

### U5. setup

- **Goal:** R6. **Files:** `lib/tasks/instant_record_toolchain.rake`, `test/toolchain_tasks_test.rb`.

### U6. try

- **Goal:** R9. **Files:** `lib/instant_record/try.rb`, `lib/instant_record/try/server.rb`, `Rakefile`, `test/try_test.rb`.
- **Test scenarios:** folder, archive, wrong digest, unpublished download, traversal in URL and archive, foreign Host, compressed copies, page fallback, sync path unanswered, HEAD, busy port.

### U7. Documents

- **Files:** `README.md`, `compiled/README.md`, `compiled/toolchain.env.example`, `CHANGELOG.md`.

### U8. Proof

- AE1 by hand, in a temporary directory, the compile under the lock; then the iOS simulator library and a lockfile with `x86_64-linux`.

## Verification Contract

- `bundle exec rake test`; `gem build` without warnings for both gemspecs.
- Demo `bin/rails test`, since a generator changes.
- AE1 as written, then the compiled demo opened in a browser through `try` with no network.

## Plan review

One combined coherence, feasibility and scope reviewer (lite, no cross-model pass). Ten findings, all taken into KTD1, KTD5, KTD6, KTD7, KTD9 and KTD11 to KTD14.

## Definition of Done

- Every requirement is met or listed as not verified. Nothing published. No abandoned code left.
