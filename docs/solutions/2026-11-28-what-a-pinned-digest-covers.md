# What a pinned digest covers

Date: 2026-11-28. From the toolchain gem (`instant_record-toolchain`), found by its plan review, its code reviews and its first builds.

## What was believed and was wrong

- **A gem whose list of files has the pinned digest is the pinned gem.** The list was pinned, and the files were compared by size. A gem with that list, another `vite.js` of the same size and a `rubygems_plugin.rb` beside it passed, and RubyGems ran the plugin. A list covers only what is hashed against it, and nothing that is not in it.
- **A `group` in the Gemfile keeps a platform gem away from a server.** It decides what is installed. What is in the lockfile must still resolve for every platform listed there, so a gem of no platform has to exist.
- **A file keeps its mode through a gem.** RubyGems applies the umask. Only the owner's executable bit can be compared.
- **Packing is repeatable when the tools are.** Which paths are scrubbed from a binary, and in what order, changes its bytes, so a change to the packer needs a new pin and the proof run again.
- **The example config is harmless.** The install generator wrote it with placeholder paths, which then counted as an override and hid the gem.
- **The suite says what Ruby 3.3 has.** `URI::RFC2396_PARSER` is missing from Ruby 3.3.3's own uri, and a bundle with a newer one hides that. A command that runs without a bundle is tested without one.

## What holds now

`ToolchainSetup#install` copies the gem, extracts it, compares every file by hash, refuses a file that is not listed and a spec that names anything to run, and installs that copy. A build checks sizes and hashes the compilers; the doctor hashes every file. The unpacked WASI SDK is checked by name, size and mode, not by content: a user who can write the cache is the user who runs the compiler.
