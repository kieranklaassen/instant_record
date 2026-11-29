/* A compiled InstantRecord app, as a native host calls it.

   Every call runs Ruby on the calling thread and none may overlap: give the
   app one serial queue. Strings are UTF-8 and NUL-terminated. A returned
   string belongs to the library and holds until the next call. */
#ifndef INSTANT_RECORD_NATIVE_H
#define INSTANT_RECORD_NATIVE_H

/* The app asks for the network through this during a "sync" call. `request`
   is "METHOD URL\n" and then the body. Answer with the status on the first
   line and then the response body, or "0\n" when the network failed. The
   call waits for the answer, so give the request a timeout. */
typedef const char *(*ir_exchange_fn)(const char *request, void *context);
void ir_set_exchange(ir_exchange_fn exchange, void *context);

/* Start the app on the SQLite file at `database_path`, creating it and its
   tables when it is new. Call once, before anything else. Returns 0 when the
   app is up. A second call is refused, and so is every other call until this
   one has succeeded (ir_error says which). */
int ir_boot(const char *database_path);

/* Close the database and work in the file at `database_path` from here on,
   creating it and its tables when it is new. A host
   that keeps each account's data apart gives each its own file and opens
   that one when the account changes. Writes
   still queued in the file that is closed stay in it and go out when it is
   opened again and synced. Returns 0 when the file is open. */
int ir_open(const char *database_path);

/* Run one entry point with `input` and return what it wrote, or NULL when
   Ruby raised (ir_error says what).

     "render"     input {"screen":"mailbox","params":{...}}   the screen as JSON
     "action"     input the same, with "action", "args" and "values"
                  (each an object of strings); render again after
     "sync"       input the sync endpoint's address    one pass: push, then pull
     "stream"     input a text/event-stream chunk      changes the host fetched
     "routes"     no input   the pages this library draws, "VERB /path/:param" a line
     "open"       input a database path                 what ir_open calls
     "notices"    input {"action":"list"|"retry"|"fork"|"dismiss",...}  quarantined sync notices
                 or {"action":"write_statuses"|"write_amend"|"write_retry"|"write_let_go",...}  how writes stand
     "branch_outbox"  input {"exclude_ids":[...]}       staged OutboxMutations summary
     "branch_replay"  input {"mutations":[...],"conflict":"lww"}  replay onto active DB
     "sync_plan", "cursor", "history", "request"       as the browser host uses them */
const char *ir_call(const char *entry, const char *input);

/* What changed during the last call: empty, "records_changed" when anything
   may have changed, or "records_changed" followed by one compact JSON delta
   per line: {"type":...,"id":...,"op":...,"changed_columns":[...],"attrs":{...}},
   plus any "sync_notice:<json>" lines for quarantined rejections or conflicts. */
const char *ir_notice(void);

/* Tables and partitions read during the last "render" or "request" call,
   as compact JSON {"tables":[...],"models":[...],"partitions":{...}}, or
   empty when nothing was tracked. */
const char *ir_reads(void);

const char *ir_error(void);

/* The pages of an open database, for another SQLite to read and write: a
   release taken over the air, whose SQLite runs in a web view. A lease is one
   write transaction on a connection of its own, and the app's own thread is
   kept for it, so begin, read and commit or rollback with no ir_call between.
   Functions that return int return 0 when they did what they say. */
typedef struct ir_pages ir_pages;
ir_pages *ir_pages_open(const char *database_path);
/* `version` changes when another connection wrote. */
int ir_pages_begin(ir_pages *pages, unsigned *page_size, unsigned *page_count, unsigned *version);
/* Pages are numbered from 1. */
int ir_pages_read(ir_pages *pages, unsigned first, unsigned count, void *into);
/* Write whole pages and end the lease: all of them, or none. The numbers
   rise, page 1 is the first, and no page past the old end is left out. */
int ir_pages_commit(ir_pages *pages, unsigned count, const unsigned *numbers, const void *data, unsigned page_count);
void ir_pages_rollback(ir_pages *pages);
/* A copy of the database at `path`, outside a lease. */
int ir_pages_copy(ir_pages *pages, const char *path);
void ir_pages_close(ir_pages *pages);

#endif
