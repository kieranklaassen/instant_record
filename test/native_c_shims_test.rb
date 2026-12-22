require "test_helper"
require "instant_record/compiler"
require "open3"
require "pathname"
require "tmpdir"

class NativeCShimsTest < ActiveSupport::TestCase
  ROOT = Pathname(__dir__).join("..")
  HEADER_DIR = ROOT.join("compiled/pipeline/native")
  NATIVE_PAGES_C = ROOT.join("compiled/pipeline/native_pages.c")
  NATIVE_SHIM_C = ROOT.join("compiled/pipeline/native_shim.c")

  test "native_pages.c compiles with strict warnings and enforces stubbed edge invariants" do
    skip "requires a C compiler (cc)" unless cc_available?

    Dir.mktmpdir do |dir|
      dir = Pathname(dir)
      write_stub_sqlite_header(dir)
      harness_c = dir.join("pages_stub_test.c")
      harness_c.write(PAGES_STUB_TEST_C)

      pages_o = dir.join("native_pages.o")
      compile!(
        cc_command, "-Wall", "-Wextra", "-Werror",
        "-I#{HEADER_DIR}", "-I#{dir}",
        "-c", NATIVE_PAGES_C.to_s, "-o", pages_o.to_s
      )

      bin = dir.join("pages_stub_test")
      compile!(
        cc_command, "-Wall", "-Wextra", "-Werror",
        "-I#{HEADER_DIR}", "-I#{dir}",
        harness_c.to_s, pages_o.to_s, "-o", bin.to_s
      )

      run_binary!(bin)
    end
  end

  test "native_pages.c enforces NULL/edge guards and page-lease commit, growth, rollback, and copy against real SQLite" do
    skip "requires a C compiler (cc)" unless cc_available?

    Dir.mktmpdir do |dir|
      dir = Pathname(dir)
      sqlite = resolve_sqlite_with_dbpage(dir)
      skip "requires SQLite compiled with SQLITE_ENABLE_DBPAGE_VTAB" unless sqlite

      pages_o = dir.join("native_pages.o")
      compile!(
        cc_command, "-Wall", "-Wextra", "-Werror",
        "-I#{HEADER_DIR}", *sqlite[:cflags],
        "-c", NATIVE_PAGES_C.to_s, "-o", pages_o.to_s
      )

      harness_c = dir.join("pages_real_test.c")
      harness_c.write(PAGES_REAL_TEST_C)
      bin = dir.join("pages_real_test")
      compile!(
        cc_command, "-Wall", "-Wextra", "-Werror",
        "-I#{HEADER_DIR}", *sqlite[:cflags],
        harness_c.to_s, pages_o.to_s, *sqlite[:ldflags],
        "-o", bin.to_s
      )

      run_binary!(bin, dir.to_s)
    end
  end

  test "native_shim.c compiles with strict warnings and enforces NULL/empty guards, exchange fallback, and lifecycle states" do
    skip "requires a C compiler (cc)" unless cc_available?

    Dir.mktmpdir do |dir|
      dir = Pathname(dir)
      dir.join("app.h").write(STUB_APP_H)

      shim_o = dir.join("native_shim.o")
      compile!(
        cc_command, "-Wall", "-Wextra", "-Werror",
        "-I#{HEADER_DIR}", "-I#{dir}",
        "-c", NATIVE_SHIM_C.to_s, "-o", shim_o.to_s
      )

      harness_c = dir.join("shim_test.c")
      harness_c.write(SHIM_TEST_C)
      bin = dir.join("shim_test")
      compile!(
        cc_command, "-Wall", "-Wextra", "-Werror",
        "-I#{HEADER_DIR}", "-I#{dir}",
        harness_c.to_s, shim_o.to_s, "-o", bin.to_s
      )

      run_binary!(bin, "normal")
      run_binary!(bin, "broken")
    end
  end

  private

  def cc_command
    ENV.fetch("CC", "cc")
  end

  def cc_available?
    !InstantRecord::Compiler::Toolchain.which(cc_command).nil?
  end

  def compile!(*cmd)
    out, err, status = Open3.capture3(*cmd)
    assert status.success?, "C compile failed (#{cmd.join(' ')}):\n#{out}#{err}"
  end

  def run_binary!(bin, *args)
    out, err, status = Open3.capture3(bin.to_s, *args)
    assert status.success?, "C test binary failed (exit #{status.exitstatus || status.termsig}):\n#{out}#{err}"
  end

  def resolve_sqlite_with_dbpage(dir)
    return { cflags: [], ldflags: ["-lsqlite3"] } if system_sqlite_supports_dbpage?(dir)

    sqlite_src = find_sqlite_amalgamation_dir
    return nil unless sqlite_src

    sqlite_o = dir.join("sqlite3.o")
    compile!(
      cc_command, "-O0",
      "-DSQLITE_THREADSAFE=0",
      "-DSQLITE_OMIT_LOAD_EXTENSION",
      "-DSQLITE_ENABLE_DBPAGE_VTAB",
      "-c", File.join(sqlite_src, "sqlite3.c"),
      "-o", sqlite_o.to_s
    )
    { cflags: ["-I#{sqlite_src}"], ldflags: [sqlite_o.to_s, "-lm"] }
  end

  def system_sqlite_supports_dbpage?(dir)
    probe_c = dir.join("probe_dbpage.c")
    probe_bin = dir.join("probe_dbpage")
    probe_c.write(<<~C)
      #include <sqlite3.h>
      int main(void) {
        sqlite3 *db = NULL;
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_open(":memory:", &db) != SQLITE_OK) return 1;
        if (sqlite3_exec(db, "CREATE TABLE t(x);", NULL, NULL, NULL) != SQLITE_OK) { sqlite3_close(db); return 1; }
        int ok = sqlite3_prepare_v2(db, "SELECT data FROM sqlite_dbpage('main') WHERE pgno = ?", -1, &stmt, NULL) == SQLITE_OK;
        sqlite3_finalize(stmt);
        sqlite3_close(db);
        return ok ? 0 : 1;
      }
    C
    _, _, compile_status = Open3.capture3(cc_command, probe_c.to_s, "-lsqlite3", "-o", probe_bin.to_s)
    return false unless compile_status.success?

    _, _, run_status = Open3.capture3(probe_bin.to_s)
    run_status.success?
  end

  def find_sqlite_amalgamation_dir
    toolchain_candidates = [
      ENV["INSTANT_RECORD_TOOLCHAIN"],
      ROOT.join("compiled/toolchain.env").to_s,
      File.expand_path("~/.cache/instant-record-tools/toolchain.env")
    ].compact.uniq

    toolchain_candidates.each do |path|
      next unless File.file?(path)

      tc = begin
        InstantRecord::Compiler::Toolchain.load(path)
      rescue InstantRecord::Compiler::BuildError
        nil
      end
      dir = tc && tc["SQLITE_SRC"]
      return dir if dir && File.file?(File.join(dir, "sqlite3.c")) && File.file?(File.join(dir, "sqlite3.h"))
    end

    tc = begin
      InstantRecord::Compiler::PackedToolchain.find
    rescue InstantRecord::Compiler::BuildError
      nil
    end
    dir = tc && tc["SQLITE_SRC"]
    return dir if dir && File.file?(File.join(dir, "sqlite3.c")) && File.file?(File.join(dir, "sqlite3.h"))

    nil
  end

  def write_stub_sqlite_header(dir)
    dir.join("sqlite3.h").write(<<~H)
      #ifndef STUB_SQLITE3_H
      #define STUB_SQLITE3_H
      #include <stddef.h>
      #include <stdint.h>

      typedef struct sqlite3 sqlite3;
      typedef struct sqlite3_stmt sqlite3_stmt;
      typedef struct sqlite3_backup sqlite3_backup;
      typedef long long sqlite3_int64;
      typedef unsigned long long sqlite3_uint64;
      typedef void (*sqlite3_destructor_type)(void *);

      #define SQLITE_OK 0
      #define SQLITE_ERROR 1
      #define SQLITE_BUSY 5
      #define SQLITE_LOCKED 6
      #define SQLITE_CANTOPEN 14
      #define SQLITE_ROW 100
      #define SQLITE_DONE 101
      #define SQLITE_OPEN_READWRITE 0x00000002
      #define SQLITE_OPEN_CREATE 0x00000004
      #define SQLITE_STATIC ((sqlite3_destructor_type)0)

      int sqlite3_open_v2(const char *filename, sqlite3 **ppDb, int flags, const char *zVfs);
      int sqlite3_close_v2(sqlite3 *db);
      int sqlite3_busy_timeout(sqlite3 *db, int ms);
      int sqlite3_exec(sqlite3 *db, const char *sql, int (*callback)(void *, int, char **, char **), void *arg, char **errmsg);
      int sqlite3_prepare_v2(sqlite3 *db, const char *zSql, int nByte, sqlite3_stmt **ppStmt, const char **pzTail);
      int sqlite3_step(sqlite3_stmt *pStmt);
      int sqlite3_reset(sqlite3_stmt *pStmt);
      int sqlite3_finalize(sqlite3_stmt *pStmt);
      int sqlite3_clear_bindings(sqlite3_stmt *pStmt);
      int sqlite3_bind_int64(sqlite3_stmt *pStmt, int idx, sqlite3_int64 val);
      int sqlite3_bind_blob64(sqlite3_stmt *pStmt, int idx, const void *val, sqlite3_uint64 n, sqlite3_destructor_type dtor);
      sqlite3_int64 sqlite3_column_int64(sqlite3_stmt *pStmt, int iCol);
      int sqlite3_column_bytes(sqlite3_stmt *pStmt, int iCol);
      const void *sqlite3_column_blob(sqlite3_stmt *pStmt, int iCol);
      int sqlite3_get_autocommit(sqlite3 *db);
      sqlite3_backup *sqlite3_backup_init(sqlite3 *pDest, const char *zDestName, sqlite3 *pSource, const char *zSourceName);
      int sqlite3_backup_step(sqlite3_backup *p, int nPage);
      int sqlite3_backup_finish(sqlite3_backup *p);
      int sqlite3_sleep(int ms);
      #endif
    H
  end

  PAGES_STUB_TEST_C = <<~'C'
    #include "instant_record_native.h"
    #include "sqlite3.h"
    #include <stdio.h>
    #include <stdlib.h>
    #include <string.h>

    struct sqlite3 { int id; };
    struct sqlite3_stmt { int kind; };
    struct sqlite3_backup { int dummy; };

    static struct sqlite3 g_source_db = { 1 };
    static struct sqlite3 g_dest_db = { 2 };
    static struct sqlite3_stmt g_stmt_page_size = { 1 };
    static struct sqlite3_stmt g_stmt_other = { 2 };
    static struct sqlite3_backup g_backup = { 1 };

    static int g_open_mode = 0; /* 0=ok, 1=fail+NULL, 2=fail+untouched */
    static int g_open_calls = 0;
    static unsigned g_reported_page_size = 4096;
    static int g_get_autocommit_null_calls = 0;
    static int g_close_calls = 0;
    static int g_close_bad_ptr_calls = 0;
    static sqlite3 *g_last_closed_db = NULL;
    static int g_busy_timeout_ms = -1;
    static sqlite3 *g_busy_timeout_db = NULL;
    static int g_backup_busy_before_done = 0;
    static int g_backup_status_code = SQLITE_BUSY;
    static int g_backup_step_calls = 0;
    static int g_sleep_calls = 0;

    static int g_failures = 0;
    #define CHECK(cond, msg) do { if (!(cond)) { fprintf(stderr, "FAIL: %s (line %d)\n", msg, __LINE__); g_failures++; } } while (0)

    static void reset_stub(void) {
      g_open_mode = 0;
      g_open_calls = 0;
      g_reported_page_size = 4096;
      g_get_autocommit_null_calls = 0;
      g_close_calls = 0;
      g_close_bad_ptr_calls = 0;
      g_last_closed_db = &g_source_db;
      g_busy_timeout_ms = -1;
      g_busy_timeout_db = NULL;
      g_backup_busy_before_done = 0;
      g_backup_status_code = SQLITE_BUSY;
      g_backup_step_calls = 0;
      g_sleep_calls = 0;
    }

    int sqlite3_open_v2(const char *filename, sqlite3 **ppDb, int flags, const char *zVfs) {
      (void)filename; (void)zVfs;
      g_open_calls++;
      if (g_open_mode == 1) { *ppDb = NULL; return SQLITE_CANTOPEN; }
      if (g_open_mode == 2) { return SQLITE_CANTOPEN; } /* intentionally leave *ppDb untouched */
      *ppDb = (flags & SQLITE_OPEN_CREATE) ? &g_dest_db : &g_source_db;
      return SQLITE_OK;
    }

    int sqlite3_close_v2(sqlite3 *db) {
      g_close_calls++;
      g_last_closed_db = db;
      if (db != NULL && db != &g_source_db && db != &g_dest_db) g_close_bad_ptr_calls++;
      return SQLITE_OK;
    }

    static void dirty_stack(void) {
      volatile unsigned char pad[256];
      for (size_t i = 0; i < sizeof pad; i++) pad[i] = 0xA5;
    }

    int sqlite3_busy_timeout(sqlite3 *db, int ms) {
      g_busy_timeout_db = db;
      g_busy_timeout_ms = ms;
      return SQLITE_OK;
    }

    int sqlite3_exec(sqlite3 *db, const char *sql, int (*cb)(void *, int, char **, char **), void *arg, char **err) {
      (void)db; (void)sql; (void)cb; (void)arg; (void)err;
      return SQLITE_OK;
    }

    int sqlite3_prepare_v2(sqlite3 *db, const char *zSql, int nByte, sqlite3_stmt **ppStmt, const char **pzTail) {
      (void)db; (void)nByte; (void)pzTail;
      *ppStmt = (strcmp(zSql, "PRAGMA page_size") == 0) ? &g_stmt_page_size : &g_stmt_other;
      return SQLITE_OK;
    }

    int sqlite3_step(sqlite3_stmt *pStmt) {
      return pStmt == &g_stmt_page_size ? SQLITE_ROW : SQLITE_DONE;
    }

    int sqlite3_reset(sqlite3_stmt *pStmt) { (void)pStmt; return SQLITE_OK; }
    int sqlite3_finalize(sqlite3_stmt *pStmt) { (void)pStmt; return SQLITE_OK; }
    int sqlite3_clear_bindings(sqlite3_stmt *pStmt) { (void)pStmt; return SQLITE_OK; }
    int sqlite3_bind_int64(sqlite3_stmt *pStmt, int idx, sqlite3_int64 val) { (void)pStmt; (void)idx; (void)val; return SQLITE_OK; }
    int sqlite3_bind_blob64(sqlite3_stmt *pStmt, int idx, const void *val, sqlite3_uint64 n, sqlite3_destructor_type dtor) {
      (void)pStmt; (void)idx; (void)val; (void)n; (void)dtor; return SQLITE_OK;
    }
    sqlite3_int64 sqlite3_column_int64(sqlite3_stmt *pStmt, int iCol) {
      (void)iCol;
      return pStmt == &g_stmt_page_size ? (sqlite3_int64)g_reported_page_size : 0;
    }
    int sqlite3_column_bytes(sqlite3_stmt *pStmt, int iCol) { (void)pStmt; (void)iCol; return 0; }
    const void *sqlite3_column_blob(sqlite3_stmt *pStmt, int iCol) { (void)pStmt; (void)iCol; return NULL; }

    int sqlite3_get_autocommit(sqlite3 *db) {
      if (!db) {
        g_get_autocommit_null_calls++;
        return 1;
      }
      return 1;
    }

    sqlite3_backup *sqlite3_backup_init(sqlite3 *pDest, const char *zDestName, sqlite3 *pSource, const char *zSourceName) {
      (void)pDest; (void)zDestName; (void)pSource; (void)zSourceName;
      return &g_backup;
    }

    int sqlite3_backup_step(sqlite3_backup *p, int nPage) {
      (void)p; (void)nPage;
      g_backup_step_calls++;
      if (g_backup_step_calls <= g_backup_busy_before_done) return g_backup_status_code;
      return SQLITE_DONE;
    }

    int sqlite3_backup_finish(sqlite3_backup *p) { (void)p; return SQLITE_OK; }
    int sqlite3_sleep(int ms) { (void)ms; g_sleep_calls++; return 0; }

    int main(void) {
      /* 1. NULL/empty paths never call sqlite3_open_v2. */
      reset_stub();
      CHECK(ir_pages_open(NULL) == NULL, "open(NULL) returns NULL");
      CHECK(ir_pages_open("") == NULL, "open(\"\") returns NULL");
      CHECK(g_open_calls == 0, "NULL/empty open never invokes sqlite3_open_v2");

      /* 2. Failed sqlite3_open_v2 leaving pages->db == NULL must not call sqlite3_get_autocommit(NULL). */
      reset_stub();
      g_open_mode = 1;
      CHECK(ir_pages_open("/tmp/missing.sqlite3") == NULL, "failed open returns NULL");
      CHECK(g_get_autocommit_null_calls == 0, "rollback guards NULL pages->db");

      /* 3. Invalid page sizes are rejected by ir_pages_open. */
      unsigned bad_sizes[] = { 0, 1, 16, 256, 511, 513, 1000, 3000, 65535, 65537, 131072 };
      for (size_t i = 0; i < sizeof bad_sizes / sizeof bad_sizes[0]; i++) {
        reset_stub();
        g_reported_page_size = bad_sizes[i];
        CHECK(ir_pages_open("/tmp/bad-size.sqlite3") == NULL, "invalid page_size rejected");
      }

      /* 4. Valid power-of-2 page sizes in [512, 65536] are accepted. */
      unsigned good_sizes[] = { 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536 };
      for (size_t i = 0; i < sizeof good_sizes / sizeof good_sizes[0]; i++) {
        reset_stub();
        g_reported_page_size = good_sizes[i];
        ir_pages *p = ir_pages_open("/tmp/good-size.sqlite3");
        CHECK(p != NULL, "valid page_size accepted");
        ir_pages_close(p);
      }

      /* 5. ir_pages_copy initializes copy=NULL, sets busy timeout, retries transient BUSY, bounds permanent LOCKED. */
      reset_stub();
      ir_pages *p = ir_pages_open("/tmp/source.sqlite3");
      CHECK(p != NULL, "source open succeeds");

      /* NULL/empty copy paths rejected without calling sqlite3_open_v2. */
      int opens_before = g_open_calls;
      CHECK(ir_pages_copy(p, NULL) == 1, "copy(NULL) rejected");
      CHECK(ir_pages_copy(p, "") == 1, "copy(\"\") rejected");
      CHECK(g_open_calls == opens_before, "NULL/empty copy never opens sqlite");

      /* Open failure leaving *ppDb untouched must pass NULL (not stack garbage) to sqlite3_close_v2. */
      g_open_mode = 2;
      g_close_bad_ptr_calls = 0;
      g_last_closed_db = &g_source_db;
      dirty_stack();
      CHECK(ir_pages_copy(p, "/tmp/dest-fail.sqlite3") == 1, "copy open failure returns 1");
      CHECK(g_close_bad_ptr_calls == 0 && g_last_closed_db == NULL, "copy initialized sqlite3 *copy = NULL");

      /* Transient SQLITE_BUSY recovers on retry and sets busy_timeout(copy, 250). */
      g_open_mode = 0;
      g_busy_timeout_ms = -1;
      g_busy_timeout_db = NULL;
      g_backup_busy_before_done = 2;
      g_backup_status_code = SQLITE_BUSY;
      g_backup_step_calls = 0;
      g_sleep_calls = 0;
      CHECK(ir_pages_copy(p, "/tmp/dest-retry.sqlite3") == 0, "transient SQLITE_BUSY succeeds on retry");
      CHECK(g_busy_timeout_db == &g_dest_db && g_busy_timeout_ms == 250, "copy sets sqlite3_busy_timeout(copy, 250)");
      CHECK(g_backup_step_calls == 3, "copy retried twice then succeeded");
      CHECK(g_sleep_calls == 2, "copy slept between transient retries");

      /* Persistent SQLITE_LOCKED terminates after bounded retries. */
      g_backup_busy_before_done = 1000;
      g_backup_status_code = SQLITE_LOCKED;
      g_backup_step_calls = 0;
      g_sleep_calls = 0;
      CHECK(ir_pages_copy(p, "/tmp/dest-locked.sqlite3") == 1, "persistent SQLITE_LOCKED fails cleanly");
      CHECK(g_backup_step_calls > 1 && g_backup_step_calls <= 20, "copy retries are bounded");
      CHECK(g_sleep_calls == g_backup_step_calls - 1, "copy does not sleep after final failed attempt");

      ir_pages_close(p);

      if (g_failures > 0) return 1;
      return 0;
    }
  C

  PAGES_REAL_TEST_C = <<~'C'
    #include "instant_record_native.h"
    #include "sqlite3.h"
    #include <stdio.h>
    #include <stdlib.h>
    #include <string.h>

    static int g_failures = 0;
    #define CHECK(cond, msg) do { if (!(cond)) { fprintf(stderr, "FAIL: %s (line %d)\n", msg, __LINE__); g_failures++; } } while (0)

    static void exec_sql(sqlite3 *db, const char *sql) {
      char *err = NULL;
      int rc = sqlite3_exec(db, sql, NULL, NULL, &err);
      if (rc != SQLITE_OK) {
        fprintf(stderr, "SQL error (%d): %s\n", rc, err ? err : "unknown");
        sqlite3_free(err);
        g_failures++;
      }
    }

    static int query_int(const char *path, const char *sql) {
      sqlite3 *db = NULL;
      int val = -1;
      if (sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) {
        sqlite3_close(db);
        return -1;
      }
      sqlite3_stmt *stmt = NULL;
      if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK && sqlite3_step(stmt) == SQLITE_ROW) {
        val = sqlite3_column_int(stmt, 0);
      }
      sqlite3_finalize(stmt);
      sqlite3_close(db);
      return val;
    }

    static int integrity_ok(const char *path) {
      sqlite3 *db = NULL;
      int ok = 0;
      if (sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) {
        sqlite3_close(db);
        return 0;
      }
      sqlite3_stmt *stmt = NULL;
      if (sqlite3_prepare_v2(db, "PRAGMA integrity_check", -1, &stmt, NULL) == SQLITE_OK && sqlite3_step(stmt) == SQLITE_ROW) {
        const unsigned char *txt = sqlite3_column_text(stmt, 0);
        ok = txt && strcmp((const char *)txt, "ok") == 0;
      }
      sqlite3_finalize(stmt);
      sqlite3_close(db);
      return ok;
    }

    static void create_seed_db(const char *path, unsigned page_size, int wal) {
      sqlite3 *db = NULL;
      CHECK(sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL) == SQLITE_OK, "seed db open");
      char pragma[64];
      snprintf(pragma, sizeof pragma, "PRAGMA page_size = %u;", page_size);
      exec_sql(db, pragma);
      if (wal) exec_sql(db, "PRAGMA journal_mode = WAL;");
      exec_sql(db, "CREATE TABLE notes(id INTEGER PRIMARY KEY, body TEXT);");
      exec_sql(db, "INSERT INTO notes(id, body) VALUES (1, 'hello'), (2, 'world');");
      sqlite3_close(db);
    }

    static void read_all_pages(const char *path, unsigned *out_size, unsigned *out_count, unsigned char **out_buf) {
      ir_pages *p = ir_pages_open(path);
      CHECK(p != NULL, "helper open db");
      unsigned ver = 0;
      CHECK(ir_pages_begin(p, out_size, out_count, &ver) == 0, "helper begin");
      *out_buf = malloc((size_t)(*out_size) * (*out_count));
      CHECK(*out_buf != NULL, "helper malloc");
      CHECK(ir_pages_read(p, 1, *out_count, *out_buf) == 0, "helper read all");
      ir_pages_rollback(p);
      ir_pages_close(p);
    }

    static void test_page_size_roundtrip(const char *dir, unsigned page_size) {
      char path[512];
      snprintf(path, sizeof path, "%s/ps_%u.sqlite3", dir, page_size);
      create_seed_db(path, page_size, 0);

      ir_pages *p = ir_pages_open(path);
      CHECK(p != NULL, "open boundary page_size db");
      unsigned ps = 0, pc = 0, ver = 0;
      CHECK(ir_pages_begin(p, &ps, &pc, &ver) == 0, "begin boundary page_size db");
      CHECK(ps == page_size && pc >= 2, "boundary page_size and count match");

      unsigned char *buf = malloc((size_t)ps * pc);
      unsigned *nums = malloc(sizeof(unsigned) * pc);
      CHECK(buf && nums, "alloc boundary buffers");
      CHECK(ir_pages_read(p, 1, pc, buf) == 0, "read boundary pages");
      for (unsigned i = 0; i < pc; i++) nums[i] = i + 1;
      CHECK(ir_pages_commit(p, pc, nums, buf, pc) == 0, "commit boundary page_size db");
      CHECK(integrity_ok(path), "boundary page_size db passes integrity_check");

      free(nums);
      free(buf);
      ir_pages_close(p);
    }

    int main(int argc, char **argv) {
      if (argc != 2) return 2;
      const char *dir = argv[1];

      /* 1. NULL/empty/missing path checks. */
      CHECK(ir_pages_open(NULL) == NULL, "open(NULL) rejected");
      CHECK(ir_pages_open("") == NULL, "open(\"\") rejected");
      char missing[512];
      snprintf(missing, sizeof missing, "%s/does_not_exist.sqlite3", dir);
      CHECK(ir_pages_open(missing) == NULL, "open(missing) rejected");
      ir_pages_rollback(NULL);
      ir_pages_close(NULL);

      /* 2. Seed primary WAL DB. */
      char primary[512];
      snprintf(primary, sizeof primary, "%s/primary.sqlite3", dir);
      create_seed_db(primary, 4096, 1);

      ir_pages *pages = ir_pages_open(primary);
      CHECK(pages != NULL, "open primary WAL db");

      /* 3. ir_pages_begin NULL output pointer guards. */
      unsigned ps = 0, pc = 0, ver = 0;
      CHECK(ir_pages_begin(NULL, &ps, &pc, &ver) == 1, "begin(NULL, ...) rejected");
      CHECK(ir_pages_begin(pages, NULL, &pc, &ver) == 1, "begin NULL page_size rejected");
      CHECK(ir_pages_begin(pages, &ps, NULL, &ver) == 1, "begin NULL page_count rejected");
      CHECK(ir_pages_begin(pages, &ps, &pc, NULL) == 1, "begin NULL version rejected");

      /* Read/commit before begin rejected. */
      unsigned char scratch[4096];
      unsigned one = 1;
      CHECK(ir_pages_read(pages, 1, 1, scratch) == 1, "read before begin rejected");
      CHECK(ir_pages_commit(pages, 1, &one, scratch, 2) == 1, "commit before begin rejected");

      /* 4. Valid begin + double-begin rejected + read guards. */
      CHECK(ir_pages_begin(pages, &ps, &pc, &ver) == 0, "valid begin succeeds");
      CHECK(ps == 4096 && pc >= 2, "primary page_size=4096 and page_count>=2");
      CHECK(ir_pages_begin(pages, &ps, &pc, &ver) == 1, "double begin rejected");

      CHECK(ir_pages_read(NULL, 1, 1, scratch) == 1, "read(NULL, ...) rejected");
      CHECK(ir_pages_read(pages, 0, 1, scratch) == 1, "read first==0 rejected");
      CHECK(ir_pages_read(pages, pc + 1, 1, scratch) == 1, "read past page_count rejected");
      CHECK(ir_pages_read(pages, 1, pc + 1, scratch) == 1, "read count past page_count rejected");
      CHECK(ir_pages_read(pages, 1, 1, NULL) == 1, "read count>0 with NULL into rejected");
      CHECK(ir_pages_read(pages, 1, 0, NULL) == 0, "read count==0 with NULL into stays safe");

      unsigned char *orig_pages = malloc((size_t)ps * pc);
      CHECK(orig_pages != NULL, "alloc orig_pages");
      CHECK(ir_pages_read(pages, 1, pc, orig_pages) == 0, "read all original pages");
      CHECK(memcmp(orig_pages, "SQLite format 3", 16) == 0, "page 1 has SQLite magic header");

      /* Copy while leased is refused. */
      char copy_path[512];
      snprintf(copy_path, sizeof copy_path, "%s/copy.sqlite3", dir);
      CHECK(ir_pages_copy(pages, copy_path) == 1, "copy while leased refused");

      /* 5. Commit NULL & invariant failures all roll back the lease cleanly. */
      CHECK(ir_pages_commit(pages, 1, NULL, orig_pages, pc) == 1, "commit NULL numbers rejected");
      CHECK(ir_pages_begin(pages, &ps, &pc, &ver) == 0, "re-begin after NULL numbers rollback");

      CHECK(ir_pages_commit(pages, 1, &one, NULL, pc) == 1, "commit NULL data rejected");
      CHECK(ir_pages_begin(pages, &ps, &pc, &ver) == 0, "re-begin after NULL data rollback");

      CHECK(ir_pages_commit(pages, 0, &one, orig_pages, pc) == 1, "commit count==0 rejected");
      CHECK(ir_pages_begin(pages, &ps, &pc, &ver) == 0, "re-begin after count==0 rollback");

      unsigned bad_first = 2;
      CHECK(ir_pages_commit(pages, 1, &bad_first, orig_pages, pc) == 1, "commit numbers[0]!=1 rejected");
      CHECK(ir_pages_begin(pages, &ps, &pc, &ver) == 0, "re-begin after numbers[0]!=1 rollback");

      CHECK(ir_pages_commit(pages, 1, &one, orig_pages, pc - 1) == 1, "commit shrinking page_count rejected");
      CHECK(ir_pages_begin(pages, &ps, &pc, &ver) == 0, "re-begin after shrink rollback");

      unsigned char *corrupt = malloc((size_t)ps * 2);
      if (!corrupt) return 1;
      memcpy(corrupt, orig_pages, ps);
      corrupt[0] = 'X';
      CHECK(ir_pages_commit(pages, 1, &one, corrupt, pc) == 1, "commit bad magic rejected");
      CHECK(ir_pages_begin(pages, &ps, &pc, &ver) == 0, "re-begin after bad magic rollback");

      memcpy(corrupt, orig_pages, ps);
      corrupt[16] = 0x04; corrupt[17] = 0x00; /* 1024 instead of 4096 */
      CHECK(ir_pages_commit(pages, 1, &one, corrupt, pc) == 1, "commit mismatched page_size header rejected");
      CHECK(ir_pages_begin(pages, &ps, &pc, &ver) == 0, "re-begin after bad page_size rollback");

      memcpy(corrupt, orig_pages, ps);
      corrupt[18] = (unsigned char)(orig_pages[18] ^ 1);
      CHECK(ir_pages_commit(pages, 1, &one, corrupt, pc) == 1, "commit mismatched journal bytes rejected");
      CHECK(ir_pages_begin(pages, &ps, &pc, &ver) == 0, "re-begin after bad journal rollback");

      memcpy(corrupt, orig_pages, ps);
      corrupt[31] = (unsigned char)(corrupt[31] + 1);
      CHECK(ir_pages_commit(pages, 1, &one, corrupt, pc) == 1, "commit mismatched header page_count rejected");
      CHECK(ir_pages_begin(pages, &ps, &pc, &ver) == 0, "re-begin after header count mismatch rollback");

      unsigned dup_nums[2] = { 1, 1 };
      memcpy(corrupt, orig_pages, ps);
      memcpy(corrupt + ps, orig_pages, ps);
      CHECK(ir_pages_commit(pages, 2, dup_nums, corrupt, pc) == 1, "commit duplicate page numbers rejected");
      CHECK(ir_pages_begin(pages, &ps, &pc, &ver) == 0, "re-begin after duplicate numbers rollback");

      unsigned oob_nums[2] = { 1, pc + 1 };
      CHECK(ir_pages_commit(pages, 2, oob_nums, corrupt, pc) == 1, "commit page number > page_count rejected");
      CHECK(ir_pages_begin(pages, &ps, &pc, &ver) == 0, "re-begin after out-of-range page number rollback");

      /* Growing by 2 pages while supplying only 1 new page must fail. */
      unsigned grown_count = pc + 2;
      memcpy(corrupt, orig_pages, ps);
      corrupt[28] = (unsigned char)(grown_count >> 24);
      corrupt[29] = (unsigned char)(grown_count >> 16);
      corrupt[30] = (unsigned char)(grown_count >> 8);
      corrupt[31] = (unsigned char)(grown_count & 0xFF);
      unsigned missing_new_nums[2] = { 1, pc + 1 };
      CHECK(ir_pages_commit(pages, 2, missing_new_nums, corrupt, grown_count) == 1, "commit missing grown page rejected");
      CHECK(ir_pages_begin(pages, &ps, &pc, &ver) == 0, "re-begin after missing grown page rollback");

      free(corrupt);
      ir_pages_rollback(pages);
      CHECK(query_int(primary, "SELECT count(*) FROM notes") == 2, "failed commits left primary DB unchanged");

      /* 6. Copy happy path + NULL/empty path rejection. */
      CHECK(ir_pages_copy(NULL, copy_path) == 1, "copy(NULL, path) rejected");
      CHECK(ir_pages_copy(pages, NULL) == 1, "copy(pages, NULL) rejected");
      CHECK(ir_pages_copy(pages, "") == 1, "copy(pages, \"\") rejected");
      CHECK(ir_pages_copy(pages, copy_path) == 0, "copy succeeds outside lease");
      CHECK(query_int(copy_path, "SELECT count(*) FROM notes") == 2, "copied DB has seeded rows");
      CHECK(integrity_ok(copy_path), "copied DB passes integrity_check");

      /* 7. Grow the copied DB in WAL mode, then commit all its pages back into primary via ir_pages_commit. */
      sqlite3 *mut = NULL;
      CHECK(sqlite3_open_v2(copy_path, &mut, SQLITE_OPEN_READWRITE, NULL) == SQLITE_OK, "open copy for growth");
      exec_sql(mut, "PRAGMA journal_mode = WAL;");
      for (int i = 3; i <= 120; i++) {
        char sql[256];
        snprintf(sql, sizeof sql, "INSERT INTO notes(id, body) VALUES (%d, '%0120d');", i, i);
        exec_sql(mut, sql);
      }
      sqlite3_close(mut);

      unsigned new_ps = 0, new_pc = 0;
      unsigned char *new_pages = NULL;
      read_all_pages(copy_path, &new_ps, &new_pc, &new_pages);
      CHECK(new_ps == ps && new_pc > pc, "mutated copy actually grew page_count");

      unsigned *all_nums = malloc(sizeof(unsigned) * new_pc);
      if (!all_nums) return 1;
      for (unsigned i = 0; i < new_pc; i++) all_nums[i] = i + 1;

      unsigned ver_before_commit = 0;
      CHECK(ir_pages_begin(pages, &ps, &pc, &ver_before_commit) == 0, "begin for growth commit");
      CHECK(ir_pages_commit(pages, new_pc, all_nums, new_pages, new_pc) == 0, "growth commit succeeds");
      CHECK(query_int(primary, "SELECT count(*) FROM notes") == 120, "primary DB reflects committed grown pages");
      CHECK(integrity_ok(primary), "primary DB passes integrity_check after growth commit");

      /* Verify version advances after another connection writes. */
      sqlite3 *other = NULL;
      CHECK(sqlite3_open_v2(primary, &other, SQLITE_OPEN_READWRITE, NULL) == SQLITE_OK, "open second connection");
      exec_sql(other, "INSERT INTO notes(id, body) VALUES (121, 'external');");
      sqlite3_close(other);
      unsigned ps2 = 0, pc2 = 0, ver_after_ext = 0;
      CHECK(ir_pages_begin(pages, &ps2, &pc2, &ver_after_ext) == 0, "begin after external write");
      CHECK(ver_after_ext != ver_before_commit, "data_version changed after external write");
      ir_pages_rollback(pages);

      /* 8. Copy against an exclusively locked destination fails cleanly without hanging. */
      char locked_path[512];
      snprintf(locked_path, sizeof locked_path, "%s/locked.sqlite3", dir);
      create_seed_db(locked_path, 4096, 0);
      sqlite3 *locker = NULL;
      CHECK(sqlite3_open_v2(locked_path, &locker, SQLITE_OPEN_READWRITE, NULL) == SQLITE_OK, "open locker");
      exec_sql(locker, "BEGIN EXCLUSIVE;");
      CHECK(ir_pages_copy(pages, locked_path) == 1, "copy to exclusively locked dest returns 1 cleanly");
      exec_sql(locker, "ROLLBACK;");
      sqlite3_close(locker);

      free(all_nums);
      free(new_pages);
      free(orig_pages);
      ir_pages_close(pages);

      /* 9. Boundary valid SQLite page sizes (512 and 65536). */
      test_page_size_roundtrip(dir, 512);
      test_page_size_roundtrip(dir, 65536);

      return g_failures > 0 ? 1 : 0;
    }
  C

  STUB_APP_H = <<~'H'
    #ifndef STUB_APP_H
    #define STUB_APP_H
    void app_boot(void);
    int app_boot_try(void (*fn)(void *), void *ctx, const char **cls, const char **msg);
    void sp_NativeBridge_s_handle_request(void);
    void sp_NativeBridge_s_sync_plan(void);
    void sp_NativeBridge_s_handle_sync(void);
    void sp_NativeBridge_s_handle_stream(void);
    void sp_NativeBridge_s_history(void);
    void sp_NativeBridge_s_cursor(void);
    void sp_NativeBridge_s_export_outbox(void);
    void sp_NativeBridge_s_import_outbox(void);
    void sp_NativeBridge_s_notices(void);
    void sp_NativeBridge_s_branch_outbox(void);
    void sp_NativeBridge_s_branch_replay(void);
    void sp_NativeBridge_s_render(void);
    void sp_NativeBridge_s_action(void);
    void sp_NativeBridge_s_routes(void);
    void sp_NativeBridge_s_open(void);
    const char *ir_host_take(const char *name);
    void ir_host_give(const char *name, const char *value);
    #endif
  H

  SHIM_TEST_C = <<~'C'
    #include "app.h"
    #include "instant_record_native.h"
    #include <ctype.h>
    #include <stdio.h>
    #include <stdlib.h>
    #include <string.h>

    static int g_failures = 0;
    #define CHECK(cond, msg) do { if (!(cond)) { fprintf(stderr, "FAIL: %s (line %d)\n", msg, __LINE__); g_failures++; } } while (0)

    static int g_boot_calls = 0;
    static int g_open_calls = 0;
    static char g_last_open_input[256];
    static int g_fail_next_try = 0;
    static const char *g_fail_cls = NULL;
    static const char *g_fail_msg = NULL;
    static char g_last_exchange_req[256];
    static void *g_last_exchange_ctx = NULL;
    static int g_exchange_calls = 0;
    static const char *g_exchange_reply = NULL;

    void app_boot(void) { g_boot_calls++; }

    int app_boot_try(void (*fn)(void *), void *ctx, const char **cls, const char **msg) {
      if (g_fail_next_try) {
        g_fail_next_try = 0;
        *cls = g_fail_cls;
        *msg = g_fail_msg;
        return 1;
      }
      fn(ctx);
      return 0;
    }

    void sp_NativeBridge_s_handle_request(void) { ir_host_give("out", "request-ok"); }
    void sp_NativeBridge_s_sync_plan(void) { ir_host_give("out", "plan-ok"); }
    void sp_NativeBridge_s_handle_sync(void) {
      ir_host_give("request", ir_host_take("in"));
      ir_host_give("out", ir_host_take("response"));
    }
    void sp_NativeBridge_s_handle_stream(void) { ir_host_give("out", "stream-ok"); }
    void sp_NativeBridge_s_history(void) { ir_host_give("out", "history-ok"); }
    void sp_NativeBridge_s_cursor(void) { ir_host_give("out", "cursor-ok"); }
    void sp_NativeBridge_s_export_outbox(void) { ir_host_give("out", "export-ok"); }
    void sp_NativeBridge_s_import_outbox(void) { ir_host_give("out", "import-ok"); }
    void sp_NativeBridge_s_notices(void) { ir_host_give("out", "notices-ok"); }
    void sp_NativeBridge_s_branch_outbox(void) { ir_host_give("out", "branch-outbox-ok"); }
    void sp_NativeBridge_s_branch_replay(void) { ir_host_give("out", "branch-replay-ok"); }
    void sp_NativeBridge_s_render(void) {
      char buf[256];
      snprintf(buf, sizeof buf, "rendered:%s", ir_host_take("in"));
      ir_host_give("out", buf);
      ir_host_give("notify", "records_changed");
      ir_host_give("reads", "{\"tables\":[\"notes\"]}");
    }
    void sp_NativeBridge_s_action(void) { ir_host_give("out", "action-ok"); }
    void sp_NativeBridge_s_routes(void) { ir_host_give("out", "GET /notes"); }
    void sp_NativeBridge_s_open(void) {
      g_open_calls++;
      snprintf(g_last_open_input, sizeof g_last_open_input, "%s", ir_host_take("in"));
      ir_host_give("out", "opened");
    }

    static const char *test_exchange(const char *request, void *ctx) {
      g_exchange_calls++;
      g_last_exchange_ctx = ctx;
      snprintf(g_last_exchange_req, sizeof g_last_exchange_req, "%s", request ? request : "<null>");
      return g_exchange_reply;
    }

    static int is_hex_64(const char *s) {
      if (!s || strlen(s) != 64) return 0;
      for (size_t i = 0; i < 64; i++) {
        if (!isxdigit((unsigned char)s[i])) return 0;
      }
      return 1;
    }

    static int run_normal(void) {
      unsetenv("BLOG_DB");
      unsetenv("SECRET_KEY_BASE");

      /* 1. NULL/unknown slot guards and asleep refusals. */
      CHECK(strcmp(ir_host_take(NULL), "") == 0, "ir_host_take(NULL) returns empty string");
      CHECK(strcmp(ir_host_take("missing"), "") == 0, "ir_host_take(unknown) returns empty string");
      ir_host_give(NULL, "ignored");
      ir_host_give("missing", "ignored");
      CHECK(strcmp(ir_notice(), "") == 0, "ir_notice empty before boot");
      CHECK(strcmp(ir_reads(), "") == 0, "ir_reads empty before boot");

      CHECK(ir_call("render", "{}") == NULL, "ir_call before boot returns NULL");
      CHECK(strcmp(ir_error(), "Call ir_boot first") == 0, "ir_call before boot reports Call ir_boot first");
      CHECK(ir_open("/tmp/db.sqlite3") == 1, "ir_open before boot returns 1");
      CHECK(strcmp(ir_error(), "Call ir_boot first") == 0, "ir_open before boot reports Call ir_boot first");
      CHECK(ir_open(NULL) == 1, "ir_open(NULL) before boot returns 1");
      CHECK(strcmp(ir_error(), "Call ir_boot first") == 0, "ir_open(NULL) before boot reports Call ir_boot first");

      /* 2. ir_boot rejects NULL and empty path without calling app_boot or leaving ASLEEP. */
      CHECK(ir_boot(NULL) == 1, "ir_boot(NULL) returns 1");
      CHECK(ir_error()[0] != '\0', "ir_boot(NULL) sets ir_error");
      CHECK(g_boot_calls == 0 && getenv("BLOG_DB") == NULL, "ir_boot(NULL) did not boot or set BLOG_DB");

      CHECK(ir_boot("") == 1, "ir_boot(\"\") returns 1");
      CHECK(ir_error()[0] != '\0', "ir_boot(\"\") sets ir_error");
      CHECK(g_boot_calls == 0 && getenv("BLOG_DB") == NULL, "ir_boot(\"\") did not boot or set BLOG_DB");

      /* Subsequent valid ir_boot still succeeds. */
      CHECK(ir_boot("/var/db/first.sqlite3") == 0, "valid ir_boot after rejected attempts succeeds");
      CHECK(g_boot_calls == 1, "app_boot called once");
      CHECK(getenv("BLOG_DB") && strcmp(getenv("BLOG_DB"), "/var/db/first.sqlite3") == 0, "BLOG_DB set to path");
      CHECK(is_hex_64(getenv("SECRET_KEY_BASE")), "SECRET_KEY_BASE generated");

      /* Second boot is refused. */
      CHECK(ir_boot("/var/db/second.sqlite3") == 1, "second ir_boot refused");
      CHECK(strstr(ir_error(), "The app boots once") != NULL, "second ir_boot error message");
      CHECK(g_boot_calls == 1, "app_boot still called once");

      /* 3. ir_open and ir_call("open", ...) when awake reject NULL/empty cleanly and accept valid path. */
      CHECK(ir_open(NULL) == 1, "ir_open(NULL) while awake rejected");
      CHECK(ir_error()[0] != '\0' && g_open_calls == 0, "ir_open(NULL) set error without calling open");
      CHECK(ir_open("") == 1, "ir_open(\"\") while awake rejected");
      CHECK(ir_error()[0] != '\0' && g_open_calls == 0, "ir_open(\"\") set error without calling open");
      CHECK(ir_call("open", NULL) == NULL, "ir_call(\"open\", NULL) while awake rejected");
      CHECK(strcmp(ir_error(), "Database path is required") == 0 && g_open_calls == 0, "ir_call(\"open\", NULL) set error without calling open");
      CHECK(ir_call("open", "") == NULL, "ir_call(\"open\", \"\") while awake rejected");
      CHECK(strcmp(ir_error(), "Database path is required") == 0 && g_open_calls == 0, "ir_call(\"open\", \"\") set error without calling open");
      CHECK(ir_open("/var/db/account2.sqlite3") == 0, "valid ir_open succeeds");
      CHECK(g_open_calls == 1 && strcmp(g_last_open_input, "/var/db/account2.sqlite3") == 0, "ir_open passed path");

      /* 4. ir_call guards NULL/empty entry, unknown entry, NULL input, slots, and raised exceptions. */
      CHECK(ir_call(NULL, "{}") == NULL, "ir_call(NULL, ...) returns NULL");
      CHECK(ir_error()[0] != '\0', "ir_call(NULL, ...) sets ir_error");
      CHECK(ir_call("", "{}") == NULL, "ir_call(\"\", ...) returns NULL");
      CHECK(ir_error()[0] != '\0', "ir_call(\"\", ...) sets ir_error");
      CHECK(ir_call("unknown_entry", "{}") == NULL, "ir_call unknown returns NULL");
      CHECK(strcmp(ir_error(), "No entry named unknown_entry") == 0, "unknown entry error");

      const char *rendered = ir_call("render", "{\"screen\":\"inbox\"}");
      CHECK(rendered && strcmp(rendered, "rendered:{\"screen\":\"inbox\"}") == 0, "render output returned");
      CHECK(strcmp(ir_notice(), "records_changed") == 0, "ir_notice captured");
      CHECK(strcmp(ir_reads(), "{\"tables\":[\"notes\"]}") == 0, "ir_reads captured");

      /* Next call resets OUT, NOTIFY, READS and accepts NULL input. */
      const char *routes = ir_call("routes", NULL);
      CHECK(routes && strcmp(routes, "GET /notes") == 0, "routes with NULL input succeeds");
      CHECK(strcmp(ir_notice(), "") == 0, "ir_notice reset on next call");
      CHECK(strcmp(ir_reads(), "") == 0, "ir_reads reset on next call");

      /* Raised Ruby exception surfaces via ir_error(). */
      g_fail_next_try = 1;
      g_fail_cls = "RuntimeError";
      g_fail_msg = "disk full";
      CHECK(ir_call("action", "{}") == NULL, "raised call returns NULL");
      CHECK(strcmp(ir_error(), "RuntimeError: disk full") == 0, "raised call formats class and message");

      /* 5. Exchange slot handling: no callback, callback returning NULL, callback returning response. */
      ir_set_exchange(NULL, NULL);
      const char *sync_none = ir_call("sync", "POST /sync\n{}");
      CHECK(sync_none && strcmp(sync_none, "0\n") == 0, "missing exchange yields 0\\n");

      int marker = 42;
      g_exchange_reply = NULL;
      ir_set_exchange(test_exchange, &marker);
      const char *sync_null = ir_call("sync", "POST /sync\nnull-reply");
      CHECK(sync_null && strcmp(sync_null, "0\n") == 0, "exchange returning NULL yields 0\\n");
      CHECK(g_exchange_calls == 1 && g_last_exchange_ctx == &marker, "exchange called with context");
      CHECK(strcmp(g_last_exchange_req, "POST /sync\nnull-reply") == 0, "exchange received request");

      g_exchange_reply = "200\n{\"ok\":true}";
      const char *sync_ok = ir_call("sync", "POST /sync\nok");
      CHECK(sync_ok && strcmp(sync_ok, "200\n{\"ok\":true}") == 0, "exchange reply forwarded");

      return g_failures > 0 ? 1 : 0;
    }

    static int run_broken(void) {
      g_fail_next_try = 1;
      g_fail_cls = "BootError";
      g_fail_msg = "corrupt schema";
      CHECK(ir_boot("/var/db/broken.sqlite3") == 1, "failed boot returns 1");
      CHECK(strcmp(ir_error(), "BootError: corrupt schema") == 0, "failed boot records error");
      CHECK(ir_boot("/var/db/retry.sqlite3") == 1, "boot after BROKEN refused");
      CHECK(ir_open("/var/db/retry.sqlite3") == 1, "open after BROKEN refused");
      CHECK(strstr(ir_error(), "did not boot") != NULL, "open after BROKEN reports broken state");
      CHECK(ir_call("routes", "") == NULL, "call after BROKEN refused");
      CHECK(strstr(ir_error(), "did not boot") != NULL, "call after BROKEN reports broken state");
      return g_failures > 0 ? 1 : 0;
    }

    int main(int argc, char **argv) {
      if (argc != 2) return 2;
      if (strcmp(argv[1], "normal") == 0) return run_normal();
      if (strcmp(argv[1], "broken") == 0) return run_broken();
      return 2;
    }
  C
end
