import assert from "node:assert/strict";
import { test } from "node:test";
import { createWorkerRuntime } from "./reactor-runtime.js";
import { SharedHandle, SharedStorage, sharedBackend, sharedDatabase } from "./shared-database.js";

const SIZE = 512;
const LOCK = "development.sqlite3.lock";
const encode = value => ({ status: 200, bytes: new TextEncoder().encode(JSON.stringify(value)) });

// The phone: a file in WAL mode, whose pages are leased one client at a time.
function phone({ pages = 3 } = {}) {
  const file = Array.from({ length: pages }, (_, n) => new Uint8Array(SIZE).fill(n + 1));
  file[0][18] = file[0][19] = 2;
  const it = { file, token: 0, leased: false, version: 1, asked: [], refuse: null };
  it.request = (path, body) => {
    const url = new URL("x:" + path);
    it.asked.push(url.pathname);
    if (it.refuse?.(url.pathname)) return { status: it.refuse(url.pathname), bytes: new Uint8Array(0) };
    if (url.pathname === "/lease") {
      if (it.leased) return { status: 503, bytes: new Uint8Array(0) };
      it.leased = true;
      return encode({ token: String(++it.token), size: SIZE, count: file.length, version: String(it.version) });
    }
    if (!it.leased || url.searchParams.get("token") !== String(it.token)) return { status: 409, bytes: new Uint8Array(0) };
    if (url.pathname === "/read") {
      const first = Number(url.searchParams.get("first"));
      const some = file.slice(first - 1, first - 1 + Number(url.searchParams.get("count")));
      const bytes = new Uint8Array(some.length * SIZE);
      some.forEach((page, n) => bytes.set(page, n * SIZE));
      return { status: 200, bytes };
    }
    it.leased = false;
    if (url.pathname === "/end") return { status: 200, bytes: new Uint8Array(0) };
    const view = new DataView(body.buffer);
    it.sent = [];
    for (let at = 8; at < body.length; at += 4 + SIZE) {
      it.sent.push(view.getUint32(at));
      file[view.getUint32(at) - 1] = body.slice(at + 4, at + 4 + SIZE);
    }
    it.length = view.getUint32(0);
    // As the C side does (native_pages.c).
    assert.deepEqual([...file[0].slice(18, 20)], [2, 2]);
    it.version++;
    return encode({ version: String(it.version) });
  };
  return it;
}

const page = value => new Uint8Array(SIZE).fill(value);
const readPage = (handle, number) => {
  const into = new Uint8Array(SIZE);
  handle.read(into, { at: (number - 1) * SIZE });
  return into;
};
// As SQLite commits: page 1 with its counter one higher, and another.
function transaction(handle, storage, number, value) {
  storage.set(LOCK, {});
  const first = readPage(handle, 1);
  const counter = new DataView(first.buffer).getUint32(24) + 1;
  for (const at of [24, 92]) new DataView(first.buffer).setUint32(at, counter);
  handle.write(page(value), { at: (number - 1) * SIZE });
  handle.write(first, { at: 0 });
  storage.delete(LOCK);
  return counter;
}

test("what a call wrote is sent once, in one commit, and read back from here", () => {
  const it = phone();
  const handle = new SharedHandle("db", it);
  const storage = new SharedStorage(handle);
  for (const value of [7, 8, 9]) {
    handle.begin();
    transaction(handle, storage, 2, value);
    assert.equal(handle.end(storage.open), true);
    assert.deepEqual(it.sent, [1, 2]);
    assert.equal(it.file[1][0], value);
  }
  assert.equal(it.asked.filter(path => path === "/read").length, 1, "pages this side wrote are not asked for again");
  handle.begin();
  assert.equal(readPage(handle, 2)[0], 9);
  handle.end();
  assert.equal(it.leased, false);
});

test("the header shows no WAL, and a counter that moves only when someone else wrote", () => {
  const it = phone();
  const handle = new SharedHandle("db", it);
  const storage = new SharedStorage(handle);
  const counter = () => {
    handle.begin();
    const first = readPage(handle, 1);
    handle.end();
    assert.deepEqual([...first.slice(18, 20)], [1, 1]);
    assert.deepEqual(first.slice(24, 28), first.slice(92, 96));
    return new DataView(first.buffer).getUint32(24);
  };
  const before = counter();
  assert.equal(counter(), before);
  handle.begin();
  const own = transaction(handle, storage, 2, 5);
  handle.end();
  assert.equal(counter(), own, "its own write is what SQLite here has");
  it.file[2] = page(77);
  it.version++;
  assert.notEqual(counter(), own);
  handle.begin();
  assert.equal(readPage(handle, 3)[0], 77);
  handle.end();
});

test("a transaction left open is not sent, and those that ended are", () => {
  const it = phone();
  const handle = new SharedHandle("db", it);
  const storage = new SharedStorage(handle);
  handle.begin();
  transaction(handle, storage, 2, 5);
  storage.set(LOCK, {});
  handle.write(page(66), { at: 2 * SIZE });
  assert.equal(handle.end(storage.open), false);
  assert.equal(it.file[1][0], 5);
  assert.equal(it.file[2][0], 3);
});

test("a file that grows is sent with no page left out", () => {
  const it = phone();
  const handle = new SharedHandle("db", it);
  const storage = new SharedStorage(handle);
  handle.begin();
  transaction(handle, storage, 6, 5);
  handle.end(storage.open);
  assert.equal(it.length, 6);
  assert.deepEqual(it.sent, [1, 4, 5, 6]);
});

test("a commit or a read that is refused, and a file that shrank, write nothing", () => {
  for (const [path, status] of [["/commit", 409], ["/read", 410]]) {
    const it = phone();
    const handle = new SharedHandle("db", it);
    const storage = new SharedStorage(handle);
    handle.begin();
    it.refuse = asked => asked === path ? status : null;
    assert.throws(() => {
      transaction(handle, storage, 2, 5);
      handle.end(storage.open);
    }, { name: "LostLease" });
    it.refuse = null;
    if (handle.leased) assert.throws(() => handle.end(), { name: "LostLease" });
    assert.equal(it.file[1][0], 2);
    assert.equal(handle.leased, false);
  }
  const it = phone();
  const handle = new SharedHandle("db", it);
  const storage = new SharedStorage(handle);
  handle.begin();
  storage.set(LOCK, {});
  handle.write(readPage(handle, 1), { at: 0 });
  handle.truncate(SIZE);
  storage.delete(LOCK);
  assert.throws(() => handle.end(), { name: "LostLease" });
  assert.equal(it.leased, false);
  assert.throws(() => readPage(handle, 1), { name: "LostLease" });
});

test("only a page of the device's own asks, and a host that fails is not taken for one that does not share", async () => {
  const never = () => assert.fail("asked");
  assert.equal(await sharedDatabase({ protocol: "https:", fetchImpl: never }), null);
  const answer = (status, body) => ({ protocol: "instant-record:", fetchImpl: async () => new Response(JSON.stringify(body), { status }) });
  assert.equal(await sharedDatabase(answer(404)), null);
  assert.equal(await sharedDatabase(answer(200, { shared: false })), null);
  assert.equal(await sharedDatabase(answer(200, { shared: true, database: "x" })), "x");
  await assert.rejects(sharedDatabase(answer(503)));
});

// A runtime whose module is a stand-in: what it was asked, and what it holds.
function worker({ held = 0, pending = null, identities = ["me", "me"], own = null, importFails = false, createCoordinator, gone = false, loses = 0 } = {}) {
  const log = [], asked = [];
  const files = new Map(own ? [["storage_backend", "opfs"], ["snapshot_revision", 4]] : []);
  let hosts = 0;
  const made = [];
  class FakeHost {
    constructor(module, options) {
      Object.assign(this, { module, options, env: options.env, shared: options.shared, cookies: new Map(), poisoned: false, id: ++hosts });
      made.push(this);
    }
    mountDatabase() {}
    restoreDatabase() { this.old = true; }
    ensureBooted() { log.push("boot"); }
    syncState() { return { exit: 0, identity: this.old ? identities[0] : identities[1], pending: this.old ? pending ?? own.rows.length : 0, held: this.old ? held : 0, notices: 0 }; }
    extractOutbox() { return own.rows; }
    importOutbox(rows) {
      log.push(["import", rows.map(row => row.id)]);
      if (importFails) this.poisoned = true;
    }
    request(method, path) {
      asked.push(`${method} ${path}`);
      if (method === "POST") return { status: 302, headers: [["Location", "/after"]], body: "", notified: true, changes: ["x"] };
      if (loses > 0) {
        loses--;
        this.poisoned = true;
        const fault = { exportName: "wasm_request", exit: "database: busy", message: "busy" };
        this.options.onFault(fault);
        return { status: 500, headers: [], body: "", fault };
      }
      return { status: 200, headers: [], body: path, host: this.id };
    }
    syncPlan() { assert.fail("the library syncs"); }
  }
  const fetches = [];
  const posted = [];
  const runtime = createWorkerRuntime({
    AppHost: FakeHost,
    PagedSyncOPFSFile: class {},
    openSnapshot() {},
    withFiles: async (_mode, op) => op(async key => files.get(key), (key, value) => files.set(key, value), key => files.delete(key)),
    openStorage: async () => ({ mode: own ? "opfs" : "indexeddb", hasDatabase: () => true, readAllBytes: () => new Uint8Array(8), close() { log.push("closed"); }, async wipe() { log.push("wiped"); } }),
    findShared: async () => "phone-db",
    shareStorage: database => ({ mode: "shared", database, handle: { gone }, fillBudgetBytes: 0, close() {}, async sync() { log.push("sync"); return { pending: 2 }; } }),
    fetchImpl: async (url, options) => {
      fetches.push([url, options.headers]);
      return new Response("{}", { status: 503 });
    },
    compileWasm: async () => ({}),
    postMessage: message => posted.push(message),
    locks: undefined,
    ...(createCoordinator ? { createCoordinator } : {}),
    storageApi: undefined,
    createChannel: () => null,
  });
  return { runtime, log, asked, files, made, fetches, posted, lose: count => { loses = count; } };
}

test("a worker that shares the phone's database boots on it, syncs nothing itself and opens no stream", async () => {
  const { runtime, log, fetches } = worker();
  const boot = await runtime.boot({ path: "/todo" });
  assert.equal(boot.storageMode, "shared");
  assert.equal(boot.first.result.body, "/todo");
  assert.deepEqual(await runtime.syncPass(), { pending: 2 });
  assert.deepEqual(log, ["boot", "sync"]);
  await new Promise(done => setTimeout(done, 60));
  assert.deepEqual(fetches, []);
  runtime.shutdown();
});

test("a page whose database was busy for a moment is drawn all the same, and what is written is written once", async () => {
  const { runtime, asked, posted, lose } = worker({ loses: 2 });
  const boot = await runtime.boot({ path: "/todo" });
  assert.equal(boot.first.result.status, 200);
  assert.deepEqual(asked, ["GET /todo", "GET /todo", "GET /todo"]);

  asked.length = 0;
  lose(1);
  await runtime.handleMessage({ data: { id: 7, type: "navigate", payload: { method: "POST", path: "/todo", body: "x=1" } } });
  const said = posted.find(message => message.id === 7).result;
  assert.deepEqual([said.result.status, said.redirected, said.finalPath], [200, true, "/after"]);
  assert.deepEqual(asked, ["POST /todo", "GET /after", "GET /after"]);
  runtime.shutdown();

  const gone = worker({ loses: 9, gone: true });
  await gone.runtime.boot({ path: "/todo" });
  assert.deepEqual(gone.asked, ["GET /todo"], "one that is gone is not waited for");
  gone.runtime.shutdown();
});

test("no page waits for another's worker", async () => {
  const scopes = [];
  for (let n = 0; n < 2; n++) {
    const { runtime } = worker({ createCoordinator: options => { scopes.push(options.scope); throw new Error("enough"); } });
    await assert.rejects(runtime.boot({ path: "/todo" }));
  }
  assert.equal(new Set(scopes).size, 2);
  assert.ok(scopes.every(scope => scope.startsWith("phone/phone-db/")));
});

test("a page whose database is gone is told to load again, and one that is busy is not", async () => {
  for (const gone of [true, false]) {
    const { runtime, made, posted } = worker({ gone });
    await runtime.boot({ path: "/todo" });
    made[0].options.onFault({ exportName: "wasm_request", exit: "database: x", message: "x" });
    assert.equal(posted.some(message => message.type === "instant_record.database_gone"), gone);
    runtime.shutdown();
  }
  const it = phone();
  const handle = new SharedHandle("db", it);
  for (const status of [503, 410]) {
    it.refuse = () => status;
    assert.throws(() => handle.begin(), { name: "LostLease" });
    assert.equal(handle.gone, status === 410);
  }
});

test("a module whose memory the phone did not take is left for a fresh one", async () => {
  const { runtime, made } = worker();
  await runtime.boot({ path: "/todo" });
  made[0].poisoned = true;
  const posted = [];
  await runtime.handleMessage({ data: { id: 1, type: "request", payload: { method: "GET", path: "/todo" } } }).then(() => posted.push(made.length));
  assert.deepEqual(posted, [2]);
  assert.equal(made[1].shared.mode, "shared");
  runtime.shutdown();
});

test("writes queued in a release's own database are carried over once, with their ids", async () => {
  const { log, files, runtime } = worker({ own: { rows: [{ id: "m1" }, { id: "m2" }] } });
  await runtime.boot({ path: "/todo" });
  assert.deepEqual(log.filter(line => line !== "boot"), [["import", ["m1", "m2"]], "sync", "closed"]);
  assert.equal(files.get("carried_over"), 4);
  assert.equal(files.get("storage_backend"), "opfs", "it is left where it is");
  runtime.shutdown();
});

test("what is another account's, held back, unnamed, unread or not taken is for another time", async () => {
  for (const options of [{ identities: ["me", "you"] }, { identities: ["", ""] }, { held: 1 }, { pending: 2 }, { importFails: true }]) {
    const { log, files, runtime } = worker({ own: { rows: [{ id: "m1" }] }, ...options });
    await runtime.boot({ path: "/todo" });
    assert.equal(files.has("carried_over"), false, JSON.stringify(options));
    assert.equal(log.some(line => Array.isArray(line)), !!options.importFails);
    runtime.shutdown();
  }
});

test("a page that cannot have the database now tells the circuit breaker nothing", async () => {
  const { runtime, made } = worker();
  await runtime.boot({ path: "/todo" });
  for (let n = 0; n < 5; n++) made[0].options.onFault({ exportName: "wasm_request", exit: "database: busy", message: "busy" });
  assert.equal(runtime.breaker.isOpen(), false);
  runtime.shutdown();
});

test("the backend reads through a lease, asks the library for a pass and is not wiped", async () => {
  const it = phone();
  const backend = sharedBackend("db", { createFile: handle => ({ handle }), request: it.request, fetchImpl: async () => new Response(JSON.stringify({ pending: 3, offline: false })) });
  assert.deepEqual(await backend.sync(), { changed: false, pending: 3, offline: false });
  await assert.rejects(backend.wipe());
  assert.equal(backend.contents().open, false);
});
