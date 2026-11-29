// The phone's own SQLite file, in place of one of the web view's.
//
// In an iOS app with the compiled library, a release taken over the air is
// served at instant-record://app and its worker reads and writes the file the
// library has open. The library's SQLite keeps the WAL, the locks and the
// crash safety (compiled/pipeline/native_pages.c). This side only says what
// its pages hold:
//
//   lease    one write transaction over there, for one call into the WASM module
//   read     whole pages, kept here until somebody else has written
//   commit   every page the call's finished transactions wrote, at once
//
// SQLite in the WASM module has no WAL and locks with a directory in memory,
// development.sqlite3.lock, which it removes as each transaction ends. Pages
// written since are not finished, and are never sent.
//
// Dependency-free, so unit tests run in Node.

export const SCHEME = "instant-record:";
export const BRIDGE = "/instant_record_database";
const READ_AHEAD = 16;
const MOST_PAGES_KEPT = 16384;
const LOCK = "development.sqlite3.lock";

export class LostLease extends Error {
  constructor(message) {
    super(message);
    this.name = "LostLease";
  }
}

// Waits for the answer: SQLite cannot be made to come back later.
export function synchronousRequest(path, body = null) {
  const request = new XMLHttpRequest();
  request.open("POST", BRIDGE + path, false);
  request.responseType = "arraybuffer";
  try {
    request.send(body ?? new Uint8Array(0));
  } catch {
    return { status: 0, bytes: new Uint8Array(0) };
  }
  return { status: request.status, bytes: new Uint8Array(request.response || new ArrayBuffer(0)) };
}

// Which database this page is to use: its id, or null for one of its own. A
// host that does not answer is no reason to start a second database.
export async function sharedDatabase({ protocol = globalThis.location?.protocol, fetchImpl = globalThis.fetch } = {}) {
  if (protocol !== SCHEME) return null;
  const response = await fetchImpl(BRIDGE + "/open", { method: "POST" });
  // A host from before there was one answers that it has no such page.
  if (response.status === 404) return null;
  if (!response.ok) throw new Error("The phone's database could not be opened.");
  const said = await response.json();
  return said.shared ? said.database : null;
}

const word = (bytes, at) => new DataView(bytes.buffer, bytes.byteOffset).getUint32(at);
const setWord = (bytes, at, value) => new DataView(bytes.buffer, bytes.byteOffset).setUint32(at, value >>> 0);

// Reads and writes like a FileSystemSyncAccessHandle, within a lease.
export class SharedHandle {
  constructor(database, { request = synchronousRequest } = {}) {
    this.database = database;
    this.request = request;
    this.pages = new Map();   // as the phone has them
    this.settled = new Map(); // of transactions that ended
    this.working = new Map(); // of one that has not
    this.token = null;
    this.pageSize = 0;
    this.version = null;
    this.counter = null;
    this.journal = null;
    this.lost = false;
    // Another database is open now, and this page's never will be again.
    this.gone = false;
  }

  get leased() { return this.token !== null; }

  ask(path, body) {
    const answer = this.request(path, body);
    if (answer.status === 200) return answer.bytes;
    this.lost = true;
    if (answer.status === 410) this.gone = true;
    throw new LostLease(answer.status === 410 ? "This page's database is no longer open." :
      answer.status === 503 ? "The phone's database is busy." : `The phone's database did not answer (${answer.status}).`);
  }

  json(path, body) { return JSON.parse(new TextDecoder().decode(this.ask(path, body))); }

  begin() {
    if (this.leased) throw new Error("The database is leased already");
    const lease = this.json("/lease?database=" + encodeURIComponent(this.database));
    this.token = lease.token;
    this.lost = false;
    this.settled.clear();
    this.working.clear();
    if (lease.version !== this.version || lease.size !== this.pageSize) {
      this.pages.clear();
      // Not what SQLite here saw last, so it forgets what it has kept.
      if (this.counter !== null) this.counter = (this.counter + 1) >>> 0;
      this.version = lease.version;
      this.pageSize = lease.size;
    }
    this.kept = this.size = this.settledSize = lease.count * lease.size;
  }

  // A transaction ended: what it wrote is whole.
  settle() {
    for (const [number, page] of this.working) this.settled.set(number, page);
    this.working.clear();
    this.settledSize = this.size;
  }

  // The call has ended. False when it left a transaction open, whose pages
  // are dropped: SQLite here then believes what is not so, and is not used again.
  end(open = false) {
    if (!this.leased) return true;
    // Whatever SQLite made of a read that failed is not written.
    if (this.lost) {
      this.drop();
      throw new LostLease("The phone's database was lost during the call.");
    }
    if (!open) this.settle();
    const token = this.token;
    if (this.settled.size === 0) {
      this.token = null;
      this.ask("/end?token=" + token);
      this.working.clear();
      return !open;
    }
    const size = this.settledSize / this.pageSize;
    const before = this.kept / this.pageSize;
    // A file can grow by a page nothing was written to.
    for (let number = before + 1; number <= size; number++) if (!this.settled.has(number)) this.settled.set(number, new Uint8Array(this.pageSize));
    const first = this.settled.get(1);
    if (!first || size < before) {
      this.drop();
      throw new LostLease("The database was written in a way that cannot be shared.");
    }
    const numbers = [...this.settled.keys()].filter(number => number <= size).sort((a, b) => a - b);
    const counter = word(first, 24);
    // With the journal the phone's file has, which is also how it is kept here.
    first.set(this.journal, 18);
    const body = new Uint8Array(8 + numbers.length * (4 + this.pageSize));
    setWord(body, 0, size);
    setWord(body, 4, numbers.length);
    let at = 8;
    for (const number of numbers) {
      setWord(body, at, number);
      const page = this.settled.get(number);
      body.set(page, at + 4);
      at += 4 + this.pageSize;
    }
    this.token = null;
    const { version } = JSON.parse(new TextDecoder().decode(this.ask("/commit?token=" + token, body)));
    for (const number of numbers) this.keep(number, this.settled.get(number));
    this.settled.clear();
    this.working.clear();
    this.version = version;
    this.counter = counter;
    return !open;
  }

  // Nothing of this call is kept.
  drop() {
    const token = this.token;
    this.token = null;
    this.settled.clear();
    this.working.clear();
    if (token !== null) try { this.request("/end?token=" + token, null); } catch { /* It ends by itself. */ }
  }

  keep(number, page) {
    if (this.pages.size >= MOST_PAGES_KEPT) this.pages.clear();
    this.pages.set(number, page);
  }

  page(number) {
    const mine = this.working.get(number) || this.settled.get(number);
    if (mine) return mine;
    let page = this.pages.get(number);
    if (!page) {
      const last = this.kept / this.pageSize;
      // A hole in the file as it grows.
      if (number > last) return new Uint8Array(this.pageSize);
      const first = number - ((number - 1) % READ_AHEAD);
      const count = Math.min(READ_AHEAD, last - first + 1);
      const bytes = this.ask(`/read?token=${this.token}&first=${first}&count=${count}`);
      if (bytes.byteLength !== count * this.pageSize) throw new LostLease("The phone's database answered too little.");
      for (let n = 0; n < count; n++) this.keep(first + n, bytes.slice(n * this.pageSize, (n + 1) * this.pageSize));
      page = this.pages.get(number) || bytes.slice((number - first) * this.pageSize, (number - first + 1) * this.pageSize);
    }
    if (number !== 1) return page;
    // As the file would be with no WAL, and changed when anyone else wrote.
    if (this.counter === null) this.counter = word(page, 24);
    this.journal = page.slice(18, 20);
    const shown = page.slice();
    shown[18] = shown[19] = 1;
    setWord(shown, 24, this.counter);
    setWord(shown, 92, this.counter);
    return shown;
  }

  held() {
    if (!this.leased) throw new LostLease("The phone's database is not leased.");
  }

  getSize() {
    this.held();
    return this.size;
  }

  read(into, { at = 0 } = {}) {
    this.held();
    const bytes = new Uint8Array(into.buffer, into.byteOffset, into.byteLength);
    let done = 0;
    while (done < bytes.byteLength && at + done < this.size) {
      const number = Math.floor((at + done) / this.pageSize) + 1;
      const within = (at + done) % this.pageSize;
      const count = Math.min(this.pageSize - within, bytes.byteLength - done, this.size - at - done);
      bytes.set(this.page(number).subarray(within, within + count), done);
      done += count;
    }
    return done;
  }

  write(data, { at = 0 } = {}) {
    this.held();
    const bytes = new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
    let done = 0;
    while (done < bytes.byteLength) {
      const number = Math.floor((at + done) / this.pageSize) + 1;
      const within = (at + done) % this.pageSize;
      const count = Math.min(this.pageSize - within, bytes.byteLength - done);
      const page = count === this.pageSize ? new Uint8Array(this.pageSize) : this.page(number).slice();
      page.set(bytes.subarray(done, done + count), within);
      this.working.set(number, page);
      done += count;
    }
    this.size = Math.max(this.size, at + bytes.byteLength);
    return done;
  }

  truncate(size) {
    this.held();
    this.size = size;
    for (const number of [...this.working.keys()]) if ((number - 1) * this.pageSize >= size) this.working.delete(number);
  }

  // The commit at the end of the call writes it down.
  flush() {}
  close() { this.drop(); }
}

// The worker's /storage folder. SQLite's lock in it says where transactions end.
export class SharedStorage extends Map {
  constructor(handle) {
    super();
    this.handle = handle;
  }

  get open() { return this.has(LOCK); }

  delete(name) {
    if (name === LOCK && this.handle.leased) this.handle.settle();
    return super.delete(name);
  }
}

// What openDatabaseStorage answers, for a database of the phone's.
export function sharedBackend(database, { createFile, request, fetchImpl = globalThis.fetch } = {}) {
  const handle = new SharedHandle(database, request ? { request } : {});
  return {
    mode: "shared",
    database,
    fallbackReason: null,
    fillBudgetBytes: 0,
    handle,
    file: createFile(handle),
    contents: () => new SharedStorage(handle),
    // The library syncs. This asks it to, and says how that went.
    async sync() {
      try {
        const response = await fetchImpl(BRIDGE + "/sync", { method: "POST" });
        if (!response.ok) return { changed: false, pending: -1, failed: true };
        return { changed: false, ...await response.json() };
      } catch {
        return { changed: false, pending: -1, offline: true };
      }
    },
    flush() {},
    close() { handle.close(); },
    async wipe() { throw new Error("The phone's database is the app's own, and is not wiped from a page."); },
  };
}
