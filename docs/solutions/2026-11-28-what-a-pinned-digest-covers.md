# What a pinned digest covers

Date: 2026-11-28. Originally from the `instant_record-toolchain` gem (since replaced by a pinned `.tar.gz` archive fetched on first compile via `PackedToolchain` and `PinnedArchive`), found by its plan review, its code reviews and its first builds.

## What was believed and was wrong

- **A package whose list of files has the pinned digest is the pinned package.** In the original gem design, the list was pinned and the files were compared by size. A gem with that list, another `vite.js` of the same size and a `rubygems_plugin.rb` beside it passed, and RubyGems ran the plugin. A list covers only what is hashed against it, and nothing that is not in it.
- **A `group` in the Gemfile keeps a platform gem away from a server.** It decides what is installed. What is in the lockfile must still resolve for every platform listed there, so a gem of no platform has to exist. (Dropping the second gem altogether removed this trap for the toolchain.)
- **A file keeps its mode through extraction.** Unpacking or installing applies the umask. Only the owner's executable bit can be compared.
- **Packing is repeatable when the tools are.** Which paths are scrubbed from a binary, and in what order, changes its bytes, so a change to the packer (`InstantRecord::Compiler::ToolchainPackage`) needs a new pin and the proof run again.
- **The example config is harmless.** The install generator wrote it with placeholder paths, which then counted as an override and hid the packaged toolchain. `InstallGenerator` no longer copies it, and `Toolchain#filled_in?` ignores placeholder paths.
- **The suite says what Ruby 3.3 has.** `URI::RFC2396_PARSER` is missing from Ruby 3.3.3's own `uri`, and a bundle with a newer one hides that. A command that runs without a bundle is tested without one.

## What holds now

There is no second gem: `InstantRecord::Compiler::PackedToolchain` (`lib/instant_record/compiler/packed_toolchain.rb`) and `PinnedArchive` (`lib/instant_record/compiler/pinned_archive.rb`) fetch a `.tar.gz` archive into a user-private cache (`0700`), verify the archive's SHA-256 against `lib/instant_record/compiler/toolchain_lock.json` before unpacking, and check the unpacked `toolchain.json` digest (`PackedToolchain.open` / `ToolchainSetup#run`). A build checks sizes, executable bits, and SHA-256 hashes of the compilers (`PackedToolchain::BINARIES`); `doctor` hashes every packed file (`PackedToolchain#altered`). The unpacked WASI SDK is checked by name, size and executable bit (`PinnedArchive#marked`), not by content: a user who can write the cache is the user who runs the compiler.
