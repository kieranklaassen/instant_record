/* The open database's pages, for another SQLite that reads and writes it: an
   over-the-air release, which runs in a web view. This SQLite keeps the WAL,
   the locks and the crash safety; the other one only says what the pages hold.
   Each lease is one write transaction on a connection of its own, through
   the sqlite_dbpage table (SQLITE_ENABLE_DBPAGE_VTAB, NativeBuild).
   Called on the thread the app runs on, as ir_call is. */
#include "instant_record_native.h"
#include "sqlite3.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct ir_pages {
  sqlite3 *db;
  sqlite3_stmt *get, *put, *version;
  unsigned page_size;
  unsigned page_count; /* as the open lease found it */
  unsigned char journal[2]; /* bytes 18 and 19 of page 1: which journal it has */
  int leased;
};

static int run(sqlite3 *db, const char *sql) { return sqlite3_exec(db, sql, NULL, NULL, NULL) == SQLITE_OK ? 0 : 1; }

static int number(sqlite3_stmt *statement, unsigned *value) {
  int row = sqlite3_step(statement) == SQLITE_ROW;
  if (row) *value = (unsigned)sqlite3_column_int64(statement, 0);
  return sqlite3_reset(statement) == SQLITE_OK && row ? 0 : 1;
}

static int ask(sqlite3 *db, const char *sql, unsigned *value) {
  sqlite3_stmt *statement;
  if (sqlite3_prepare_v2(db, sql, -1, &statement, NULL) != SQLITE_OK) return 1;
  int failed = number(statement, value);
  sqlite3_finalize(statement);
  return failed;
}

static int valid_page_size(unsigned size) {
  return size >= 512 && size <= 65536 && (size & (size - 1)) == 0;
}

ir_pages *ir_pages_open(const char *database_path) {
  if (!database_path || !database_path[0]) return NULL;
  ir_pages *pages = calloc(1, sizeof *pages);
  if (!pages) return NULL;
  /* Never created here: what is not there is not shared. */
  if (sqlite3_open_v2(database_path, &pages->db, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) goto failed;
  sqlite3_busy_timeout(pages->db, 250);
  if (run(pages->db, "PRAGMA synchronous = NORMAL")) goto failed;
  if (ask(pages->db, "PRAGMA page_size", &pages->page_size) || !valid_page_size(pages->page_size)) goto failed;
  if (sqlite3_prepare_v2(pages->db, "SELECT data FROM sqlite_dbpage('main') WHERE pgno = ?", -1, &pages->get, NULL) != SQLITE_OK) goto failed;
  if (sqlite3_prepare_v2(pages->db, "INSERT INTO sqlite_dbpage(pgno, data, schema) VALUES (?, ?, 'main')", -1, &pages->put, NULL) != SQLITE_OK) goto failed;
  if (sqlite3_prepare_v2(pages->db, "PRAGMA data_version", -1, &pages->version, NULL) != SQLITE_OK) goto failed;
  return pages;
failed:
  ir_pages_close(pages);
  return NULL;
}

/* Takes the write lock, so that nothing else writes until the lease ends. */
int ir_pages_begin(ir_pages *pages, unsigned *page_size, unsigned *page_count, unsigned *version) {
  if (!pages || pages->leased || !page_size || !page_count || !version) return 1;
  if (run(pages->db, "BEGIN IMMEDIATE")) return 1;
  pages->leased = 1;
  unsigned current_version = 0;
  int failed = ask(pages->db, "PRAGMA page_count", &pages->page_count) || pages->page_count == 0 || number(pages->version, &current_version);
  unsigned char *first = failed ? NULL : malloc(pages->page_size);
  if (!first || ir_pages_read(pages, 1, 1, first)) failed = 1;
  else memcpy(pages->journal, first + 18, 2);
  free(first);
  if (failed) {
    ir_pages_rollback(pages);
    return 1;
  }
  *page_size = pages->page_size;
  *page_count = pages->page_count;
  *version = current_version;
  return 0;
}

int ir_pages_read(ir_pages *pages, unsigned first, unsigned count, void *into) {
  if (!pages || !pages->leased || first == 0 || first > pages->page_count || count > pages->page_count - first + 1 || (count > 0 && !into)) return 1;
  for (unsigned i = 0; i < count; i++) {
    sqlite3_bind_int64(pages->get, 1, (sqlite3_int64)first + i);
    const void *blob = NULL;
    int ok = sqlite3_step(pages->get) == SQLITE_ROW && sqlite3_column_bytes(pages->get, 0) == (int)pages->page_size;
    if (ok) {
      blob = sqlite3_column_blob(pages->get, 0);
      ok = blob != NULL;
    }
    if (ok) memcpy((char *)into + (size_t)i * pages->page_size, blob, pages->page_size);
    if (sqlite3_reset(pages->get) != SQLITE_OK || !ok) return 1;
  }
  return 0;
}

static unsigned word(const unsigned char *at) { return (unsigned)at[0] << 24 | (unsigned)at[1] << 16 | (unsigned)at[2] << 8 | at[3]; }

/* All of them or none, and the lease ends either way. `numbers` rise, page 1
   is among them, and every page past the old end is. */
int ir_pages_commit(ir_pages *pages, unsigned count, const unsigned *numbers, const void *data, unsigned page_count) {
  if (!pages || !pages->leased) return 1;
  const unsigned char *bytes = data;
  unsigned grown = page_count < pages->page_count ? 0 : page_count - pages->page_count, new_pages = 0;
  int ok = count > 0 && numbers && bytes && numbers[0] == 1 && page_count >= pages->page_count;
  /* Still a database of this page size and length, in the journal mode it was in. */
  ok = ok && memcmp(bytes, "SQLite format 3", 16) == 0 && word(bytes + 28) == page_count && memcmp(bytes + 18, pages->journal, 2) == 0;
  ok = ok && (((unsigned)bytes[16] << 8 | bytes[17]) == (pages->page_size == 65536 ? 1 : pages->page_size));
  for (unsigned i = 0; ok && i < count; i++) {
    ok = numbers[i] <= page_count && (i == 0 || numbers[i] > numbers[i - 1]);
    if (numbers[i] > pages->page_count) new_pages++;
  }
  ok = ok && new_pages == grown;
  for (unsigned i = 0; ok && i < count; i++) {
    sqlite3_bind_int64(pages->put, 1, numbers[i]);
    sqlite3_bind_blob64(pages->put, 2, bytes + (size_t)i * pages->page_size, pages->page_size, SQLITE_STATIC);
    ok = sqlite3_step(pages->put) == SQLITE_DONE;
    if (sqlite3_reset(pages->put) != SQLITE_OK) ok = 0;
    sqlite3_clear_bindings(pages->put);
  }
  ok = ok && !run(pages->db, "COMMIT");
  if (!ok) {
    ir_pages_rollback(pages);
    return 1;
  }
  pages->leased = 0;
  return 0;
}

void ir_pages_rollback(ir_pages *pages) {
  if (!pages) return;
  if (pages->db && !sqlite3_get_autocommit(pages->db)) run(pages->db, "ROLLBACK");
  pages->leased = 0;
}

/* A copy as of now, for a release to be tried on. */
int ir_pages_copy(ir_pages *pages, const char *path) {
  if (!pages || pages->leased || !path || !path[0]) return 1;
  sqlite3 *copy = NULL;
  int failed = 1;
  if (sqlite3_open_v2(path, &copy, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL) == SQLITE_OK) {
    sqlite3_busy_timeout(copy, 250);
    sqlite3_backup *backup = sqlite3_backup_init(copy, "main", pages->db, "main");
    if (backup) {
      const int max_attempts = 10;
      int step = SQLITE_OK;
      for (int attempt = 0; attempt < max_attempts; attempt++) {
        step = sqlite3_backup_step(backup, -1);
        if (step != SQLITE_BUSY && step != SQLITE_LOCKED) break;
        if (attempt + 1 < max_attempts) sqlite3_sleep(25);
      }
      int finished = sqlite3_backup_finish(backup);
      failed = finished != SQLITE_OK || step != SQLITE_DONE;
    }
  }
  sqlite3_close_v2(copy);
  return failed;
}

void ir_pages_close(ir_pages *pages) {
  if (!pages) return;
  ir_pages_rollback(pages);
  sqlite3_finalize(pages->get);
  sqlite3_finalize(pages->put);
  sqlite3_finalize(pages->version);
  sqlite3_close_v2(pages->db);
  free(pages);
}
