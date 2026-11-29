# The phone's database is in WAL mode, with a pool of connections

A compiled library's SQLite file looks like one plain file with one connection: `EntryBuilder` sets nothing but a cache size. It is not. The emitted runtime (`runtime/db.rb`, `DbPool::PRAGMAS`) opens 8 connections, sets `journal_mode=WAL` and maps 256 MB. A new database had 4 KB in its file and 465 KB in `-wal`. The WASM module has the same pragmas and no WAL (`SQLITE_OMIT_WAL`), so it is in `journal_mode=MEMORY`.

So anything outside the library that reads the file's bytes reads an old database, and anything that writes them destroys it. Ask the library's own SQLite:

- for pages, through `sqlite_dbpage` (`compiled/pipeline/native_pages.c`). It reads and writes whole pages in an ordinary transaction, and grows the file. The whole-file header must keep its bytes 18 and 19, the journal mode, or the commit is refused.
- for a copy, with the backup API.

Four more that cost time:

- The WASM SQLite locks with a directory, `development.sqlite3.lock`, in its memory file system, and removes it as each transaction ends. In `locking_mode = NORMAL` that says exactly which page writes are whole.
- In WAL mode the change counter in page 1 does not say that someone wrote. `PRAGMA data_version` does, for writes of other connections only.
- Another copy of SQLite in one process (Apple's `libsqlite3` beside the library's) is not safe on one file: closing a file there drops the other's POSIX locks.
- A web view that is not in a window may be put to sleep with its worker, in the simulator and on a Mac. What it asked for has been answered, and nothing reads the answer until a script is run in it. `WKPreferences.inactiveSchedulingPolicy = .none` did not prevent it. So no page may depend on another web view's worker: each page that shares the phone's database has its own.
