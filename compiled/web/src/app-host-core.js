// Core AppHost factory (zero external dependencies) so both the browser bundle
// (via @bjorn3/browser_wasi_shim in app-host.js) and Node replay/tests share
// the exact same WASI host, OPFS/IndexedDB storage mount, fault detection,
// notification bridge, and flight recorder integration.
import { parseReads, readNotice } from "./changes.js";
import { WasmFaultError, buildFault, isTrapExit, readEvents } from "./faults.js";
import { buildHttpRequest } from "./http-headers.js";

const encoder = new TextEncoder();
const decoder = new TextDecoder();

export function createAppHostClass({ WASI, File, OpenFile, Directory, PreopenDirectory, ConsoleStdout }) {
  class ResponseFile extends File {
    constructor(host) {
      super(new Uint8Array());
      this.host = host;
    }

    path_open(oflags, rights, fdFlags) {
      const reqFile = this.host.hostDir.contents.get("request") || this.host.requestFile;
      const text = decoder.decode(reqFile.data);
      const newline = text.indexOf("\n");
      const firstLine = newline < 0 ? text : text.slice(0, newline);
      const [method, url] = firstLine.split(" ");
      let rest = newline < 0 ? "" : text.slice(newline + 1);
      const headers = {};
      const split = rest.indexOf("\n\n");
      if (split >= 0) {
        const candidate = rest.slice(0, split).split("\n");
        if (candidate.every(line => /^[A-Za-z0-9-]+: /.test(line))) {
          for (const line of candidate) {
            const colon = line.indexOf(": ");
            headers[line.slice(0, colon)] = line.slice(colon + 2);
          }
          rest = rest.slice(split + 2);
        }
      }
      let status = 0;
      let body = "";
      try {
        ({ status, body } = this.host.exchange(method, url, rest, headers));
      } catch {
        status = 0; // offline: the gem's transport raises Transport::Error and the outbox keeps the write
      }
      this.host.exchanges.push(`${method} ${url} -> ${status}`);
      const record = {
        method,
        url,
        requestBody: rest,
        status,
        responseBody: body == null ? "" : String(body),
      };
      if (Object.keys(headers).length > 0) record.requestHeaders = headers;
      this.host.exchangeRecords.push(record);
      this.data = encoder.encode(`${status}\n${body ?? ""}`);
      return super.path_open(oflags, rights, fdFlags);
    }
  }

  return class AppHost {
    // exchange(method, url, body, headers) -> { status, body }, synchronous.
    constructor(module, { exchange, env = {}, onFault = null, onEvents = null, onSuccess = null, recorder = null, clock = () => Date.now(), shared = null } = {}) {
      this.module = module;
      this.exchange = exchange;
      this.onFault = onFault;
      this.onEvents = onEvents;
      this.onSuccess = onSuccess;
      this.recorder = recorder;
      this.clock = clock;
      this.env = {
        SPINEL_GC_SLAB_MB: "8",
        DATABASE_POOL_SIZE: "1",
        RAILS_ENV: "production",
        SECRET_KEY_BASE: randomHex(64),
        ...env,
      };
      // A database that another SQLite writes too, leased for each call (shared-database.js).
      this.lease = shared?.handle || null;
      this.storage = new Directory(shared ? shared.contents() : new Map());
      this.inFile = new File(new Uint8Array());
      this.outFile = new File(new Uint8Array());
      this.requestFile = new File(new Uint8Array());
      this.notifyFile = new File(new Uint8Array());
      this.eventsFile = new File(new Uint8Array());
      this.hostDir = new Directory(new Map([
        ["in", this.inFile],
        ["out", this.outFile],
        ["request", this.requestFile],
        ["response", new ResponseFile(this)],
        ["notify", this.notifyFile],
        ["events", this.eventsFile],
        ...(shared ? [["shared", new File(encoder.encode("1"))]] : []),
      ]));
      this.root = new Map([
        ["storage", this.storage],
        ["tmp", new Directory(new Map())],
        ["host", this.hostDir],
      ]);
      this.cookies = new Map();
      this.exchanges = [];
      this.exchangeRecords = [];
      this.errors = [];
      this.schemaVersion = 0;
      this.instance = null;
      this.poisoned = false;
      this.lastFault = null;
    }

    // The SQLite file's byte length without copying its contents.
    databaseSize() {
      const file = this.storage.contents.get("development.sqlite3");
      if (!file) return 0;
      if (typeof file.byteLength === "function") return file.byteLength();
      if (file.data) return file.data.byteLength;
      if (file.size !== undefined) return Number(file.size);
      return 0;
    }

    // The SQLite file's bytes, for persisting between page loads (null before the first run).
    databaseBytes() {
      const file = this.storage.contents.get("development.sqlite3");
      if (!file) return null;
      if (this.lease && !this.lease.leased) return this.leased(() => file.readAll());
      if (typeof file.readAll === "function") return file.readAll();
      return file.data ?? null;
    }

    // Flush dirty pages when backed by a page-level OPFS sync handle.
    flushDatabase() {
      const file = this.storage.contents.get("development.sqlite3");
      if (file && typeof file.flush === "function") file.flush();
    }

    // Mount an existing WASI Inode (such as PagedSyncOPFSFile) at /storage/development.sqlite3.
    mountDatabase(inode, schemaVersion = 0) {
      this.schemaVersion = Number(schemaVersion) || 0;
      this.storage.contents.set("development.sqlite3", inode);
      this.hostDir.contents.set("schema_version", new File(encoder.encode(String(this.schemaVersion).padStart(20, "0"))));
      if (this.recorder?.enabled) {
        this.recorder.captureCheckpoint(this.snapshotForRecorder());
      }
    }

    // Independent copy-on-write snapshot of the live SQLite bytes for staging branches.
    cloneDatabaseBytes() {
      const bytes = this.databaseBytes();
      return bytes ? new Uint8Array(bytes) : null;
    }

    restoreDatabase(bytes, schemaVersion = 0) {
      const copy = bytes instanceof Uint8Array ? bytes.slice() : new Uint8Array(bytes);
      this.mountDatabase(new File(copy), schemaVersion);
    }

    restoreForOutboxExtraction(bytes) {
      const copy = bytes instanceof Uint8Array ? bytes.slice() : new Uint8Array(bytes);
      this.storage.contents.set("development.sqlite3", new File(copy));
      this.hostDir.contents.set("recovery", new File(encoder.encode("extract_outbox")));
    }

    extractOutbox(bytes) {
      if (!bytes || !bytes.length) return [];
      this.restoreForOutboxExtraction(bytes);
      const result = this.call("wasm_export_outbox", new Uint8Array());
      if (result.exit !== 0) {
        throw new WasmFaultError(
          result.fault || buildFault({ exportName: "wasm_export_outbox", exit: result.exit, errors: result.errors, at: this.clock() }),
        );
      }
      const parsed = JSON.parse(decoder.decode(result.out) || "[]");
      return Array.isArray(parsed) ? parsed : [];
    }

    importOutbox(rows) {
      if (!Array.isArray(rows) || rows.length === 0) return { imported: 0 };
      const result = this.call("wasm_import_outbox", encoder.encode(JSON.stringify(rows)));
      if (result.exit !== 0) {
        throw new WasmFaultError(
          result.fault || buildFault({ exportName: "wasm_import_outbox", exit: result.exit, errors: result.errors, at: this.clock() }),
        );
      }
      return JSON.parse(decoder.decode(result.out) || '{"imported":0}');
    }

    snapshotForRecorder() {
      return {
        dbBytes: this.databaseBytes(),
        schemaVersion: this.schemaVersion,
        env: this.env,
        cookies: this.cookies,
      };
    }

    // Lazily instantiate and boot the WASI reactor once (after restoreDatabase/mountDatabase
    // has placed any saved SQLite file into /storage).
    ensureBooted() {
      if (this.instance) return;
      if (this.lease && !this.lease.leased) {
        this.leased(() => this.ensureBooted());
        if (this.poisoned) throw new WasmFaultError(this.lastFault);
        return;
      }
      if (this.poisoned) {
        throw new WasmFaultError(
          this.lastFault ||
            buildFault({
              exportName: "wasm_boot",
              exit: "trap: instance poisoned",
              trapped: true,
              fatal: true,
              at: this.clock(),
            }),
        );
      }
      this.errors = [];
      const fds = [
        new OpenFile(new File(new Uint8Array())),
        new OpenFile(new File(new Uint8Array())),
        ConsoleStdout.lineBuffered((line) => this.errors.push(line)),
        new PreopenDirectory("/", this.root),
      ];
      const wasi = new WASI(
        ["app"],
        Object.entries(this.env).map(([key, value]) => `${key}=${value}`),
        fds,
        { debug: false },
      );
      const imports = { ...wasi.wasiImport };
      for (const name of ["sock_accept", "sock_recv", "sock_send", "sock_shutdown"]) imports[name] = () => 58; // ENOTSUP
      const instance = new WebAssembly.Instance(this.module, { wasi_snapshot_preview1: imports });
      wasi.initialize(instance);
      try {
        instance.exports.wasm_boot();
      } catch (error) {
        this.poisoned = true;
        const lost = error?.name === "LostLease";
        const fault = buildFault({
          exportName: "wasm_boot",
          exit: `${lost ? "database" : "trap"}: ${error?.message || String(error)}`,
          errors: this.errors.slice(),
          trapped: !lost,
          fatal: !lost,
          stack: error?.stack || null,
          at: this.clock(),
        });
        this.lastFault = fault;
        this.onFault?.(fault);
        throw new WasmFaultError(fault, { cause: error });
      }
      this.instance = instance;
    }

    // Run with the shared database leased, and hand over what was written.
    leased(work) {
      this.lease.begin();
      let done = false;
      try {
        const result = work();
        done = !this.poisoned;
        return result;
      } finally {
        if (done) this.handOver();
        else this.lease.drop();
      }
    }

    // What SQLite here has in memory is so only when the phone has taken it.
    handOver() {
      let why = null;
      try {
        if (!this.lease.end(this.storage.contents.open)) why = "A transaction was left open.";
      } catch (error) {
        why = error?.message || String(error);
        this.lease.drop();
      }
      if (!why) return;
      this.poisoned = true;
      this.lastFault = buildFault({ exportName: "database", exit: `database: ${why}`, errors: this.errors?.slice() || [], trapped: false, fatal: false, at: this.clock() });
    }

    // The call of a page whose database is shared, within a lease of its own.
    call(exportName, inputBytes) {
      if (!this.lease || this.lease.leased || this.poisoned) return this.perform(exportName, inputBytes);
      let result;
      try {
        result = this.leased(() => this.perform(exportName, inputBytes));
      } catch (error) {
        const fault = error?.fault || buildFault({ exportName, exit: `database: ${error?.message || String(error)}`, errors: [], trapped: false, fatal: false, at: this.clock() });
        this.lastFault = fault;
        if (!error?.fault) this.onFault?.(fault);
        return { exit: fault.exit, out: new Uint8Array(), errors: [], events: [], trapped: false, fault };
      }
      if (this.poisoned && !result.fault) {
        // It ran, and the phone did not take what it wrote.
        this.onFault?.(this.lastFault);
        return { ...result, exit: this.lastFault.exit, out: new Uint8Array(), fault: this.lastFault };
      }
      return result;
    }

    perform(exportName, inputBytes) {
      const payload = inputBytes instanceof Uint8Array ? inputBytes : new Uint8Array(inputBytes || 0);
      this.errors = [];
      this.exchangeRecords = [];
      this.eventsFile.data = new Uint8Array();
      this.hostDir.contents.set("events", this.eventsFile);

      if (this.poisoned) {
        // Lost with its database, it is no trap: the next call has a fresh one.
        const lost = String(this.lastFault?.exit ?? "").startsWith("database:");
        const fault = buildFault({
          exportName,
          exit: lost ? this.lastFault.exit : "trap: instance poisoned after previous fatal trap",
          errors: this.lastFault?.errors || [],
          trapped: !lost,
          fatal: !lost,
          at: this.clock(),
        });
        this.lastFault = fault;
        this.onFault?.(fault);
        return { exit: fault.exit, out: new Uint8Array(), errors: fault.errors.slice(), events: [], trapped: !lost, fault };
      }

      this.ensureBooted();

      const preCallSnapshot = this.recorder?.enabled ? this.snapshotForRecorder() : null;

      this.inFile.data = payload;
      this.hostDir.contents.set("in", this.inFile);
      this.outFile.data = new Uint8Array();
      this.hostDir.contents.set("out", this.outFile);

      let exit;
      let trapped = false;
      let stack = null;
      try {
        exit = this.instance.exports[exportName]();
      } catch (error) {
        // The phone's database went away under it, which is no fault of the module's.
        const lost = error?.name === "LostLease";
        trapped = !lost;
        this.poisoned = true;
        exit = `${lost ? "database" : "trap"}: ${error?.message || String(error)}`;
        stack = error?.stack || null;
      }

      const outEntry = this.hostDir.contents.get("out") || this.outFile;
      const eventsEntry = this.hostDir.contents.get("events") || this.eventsFile;
      const events = readEvents(decoder.decode(eventsEntry.data));
      const errors = this.errors.slice();
      const fault = exit === 0
        ? null
        : buildFault({
            exportName,
            exit,
            errors,
            trapped: trapped || isTrapExit(exit),
            fatal: trapped || isTrapExit(exit),
            stack,
            at: this.clock(),
          });

      if (events.length > 0) this.onEvents?.(events, exportName);
      if (fault) {
        this.lastFault = fault;
        this.onFault?.(fault);
      } else {
        this.onSuccess?.(exportName);
      }

      const outcome = { exit, out: outEntry.data, errors, events, trapped: !!fault?.trapped, fault };
      if (this.recorder?.enabled) {
        this.recorder.recordStep({
          exportName,
          inputBytes: payload,
          exchanges: this.exchangeRecords,
          outcome,
          preCallSnapshot,
        });
      }
      return outcome;
    }

    // One HTTP request through the app's own router and controllers.
    request(method, path, { body = "", contentType, headers = {} } = {}) {
      const input = buildHttpRequest(method, path, { body, contentType, headers, cookies: this.cookies });

      this.notifyFile.data = new Uint8Array();
      this.hostDir.contents.set("notify", this.notifyFile);
      const result = this.call("wasm_request", input);
      const text = decoder.decode(result.out);
      const split = text.indexOf("\n\n");
      const lines = (split < 0 ? text : text.slice(0, split)).split("\n");
      const responseHeaders = [];
      let reads = null;
      for (const line of lines.slice(1)) {
        const colon = line.indexOf(": ");
        if (colon < 0) continue;
        const name = line.slice(0, colon);
        const value = line.slice(colon + 2);
        const lower = name.toLowerCase();
        if (lower === "set-cookie") {
          const pair = value.split(";")[0];
          const equals = pair.indexOf("=");
          if (/max-age=0/i.test(value)) this.cookies.delete(pair.slice(0, equals));
          else this.cookies.set(pair.slice(0, equals), pair.slice(equals + 1));
        } else {
          if (lower === "x-instant-record-reads") reads = parseReads(value);
          responseHeaders.push([name, value]);
        }
      }
      const status = Number(lines[0]) || 500;
      const notifyEntry = this.hostDir.contents.get("notify") || this.notifyFile;
      return {
        status,
        headers: responseHeaders,
        body: split < 0 ? "" : text.slice(split + 2),
        reads,
        ...readNotice(decoder.decode(notifyEntry.data)),
        exit: result.exit,
        errors: result.errors,
        events: result.events,
        fault: result.fault,
      };
    }

    // One pass of the gem's own sync loop (InstantRecord::Client.sync_pass).
    syncPlan() {
      const result = this.call("wasm_sync_plan", new Uint8Array());
      if (result.exit !== 0) {
        throw new WasmFaultError(
          result.fault || buildFault({ exportName: "wasm_sync_plan", exit: result.exit, errors: result.errors, at: this.clock() }),
        );
      }
      return JSON.parse(decoder.decode(result.out));
    }

    sync(endpoint, exchange = this.exchange) {
      this.notifyFile.data = new Uint8Array();
      this.hostDir.contents.set("notify", this.notifyFile);
      this.exchanges = [];
      const previousExchange = this.exchange;
      let result;
      try {
        this.exchange = exchange;
        result = this.call("wasm_sync", encoder.encode(endpoint || ""));
      } finally {
        this.exchange = previousExchange;
      }
      const text = decoder.decode(result.out);
      const notifyEntry = this.hostDir.contents.get("notify") || this.notifyFile;
      const nextRelease = /next_release_ms=(\d+)/.exec(text);
      return {
        changed: result.exit === 0 && text.startsWith("changed"),
        pending: result.exit === 0 ? Number(/pending=(\d+)/.exec(text)?.[1] ?? -1) : -1,
        held: result.exit === 0 ? Number(/held=(\d+)/.exec(text)?.[1] ?? 0) : 0,
        nextReleaseMs: result.exit === 0 && nextRelease ? Number(nextRelease[1]) : null,
        cursor: result.exit === 0 ? Number(/cursor=(\d+)/.exec(text)?.[1] ?? 0) : 0,
        ...readNotice(decoder.decode(notifyEntry.data)),
        exchanges: this.exchanges,
        exit: result.exit,
        errors: result.errors,
        events: result.events,
        fault: result.fault,
      };
    }

    // Merge pre-fetched push/bootstrap responses into SQLite by mutation_id
    // without discarding acks when newer local edits landed during the fetch.
    applySync(endpoint, { push = null, bootstrap = null } = {}) {
      this.notifyFile.data = new Uint8Array();
      this.hostDir.contents.set("notify", this.notifyFile);
      this.exchanges = [];
      const payload = JSON.stringify({
        endpoint: endpoint || "",
        push,
        bootstrap,
      });
      const result = this.call("wasm_sync", encoder.encode(payload));
      if (result.exit !== 0) {
        throw new WasmFaultError(
          result.fault || buildFault({ exportName: "wasm_sync", exit: result.exit, errors: result.errors, at: this.clock() }),
        );
      }
      const text = decoder.decode(result.out);
      const notifyEntry = this.hostDir.contents.get("notify") || this.notifyFile;
      const nextRelease = /next_release_ms=(\d+)/.exec(text);
      return {
        changed: text.startsWith("changed"),
        pending: Number(/pending=(\d+)/.exec(text)?.[1] ?? -1),
        held: Number(/held=(\d+)/.exec(text)?.[1] ?? 0),
        nextReleaseMs: nextRelease ? Number(nextRelease[1]) : null,
        cursor: Number(/cursor=(\d+)/.exec(text)?.[1] ?? 0),
        progressed: /progressed=1\b/.test(text),
        failed: /failed=1\b/.test(text),
        quarantined: Number(/quarantined=(\d+)/.exec(text)?.[1] ?? 0),
        ...readNotice(decoder.decode(notifyEntry.data)),
        exchanges: this.exchanges,
        exit: result.exit,
        errors: result.errors,
        events: result.events,
        fault: result.fault,
      };
    }

    // Feed an SSE batch fetched asynchronously by the worker into InstantRecord::Client.consume_stream.
    consumeStream(chunk) {
      this.notifyFile.data = new Uint8Array();
      this.hostDir.contents.set("notify", this.notifyFile);
      const result = this.call("wasm_stream", encoder.encode(chunk));
      const text = decoder.decode(result.out);
      const notifyEntry = this.hostDir.contents.get("notify") || this.notifyFile;
      return {
        applied: result.exit === 0 ? Number(/applied=(\d+)/.exec(text)?.[1] ?? 0) : 0,
        cursor: result.exit === 0 ? Number(/cursor=(\d+)/.exec(text)?.[1] ?? 0) : 0,
        bootstrapped: result.exit === 0 ? !text.includes("bootstrap=needed") : true,
        ...readNotice(decoder.decode(notifyEntry.data)),
        exit: result.exit,
        errors: result.errors,
        events: result.events,
        fault: result.fault,
      };
    }

    history(key, response = "") {
      const result = this.call("wasm_history", encoder.encode(JSON.stringify({ key, response })));
      if (result.exit !== 0) {
        throw new WasmFaultError(
          result.fault || buildFault({ exportName: "wasm_history", exit: result.exit, errors: result.errors, at: this.clock() }),
        );
      }
      return JSON.parse(decoder.decode(result.out));
    }

    notices(request = { action: "list" }) {
      this.notifyFile.data = new Uint8Array();
      this.hostDir.contents.set("notify", this.notifyFile);
      const result = this.call("wasm_notices", encoder.encode(JSON.stringify(request)));
      if (result.exit !== 0) {
        throw new WasmFaultError(
          result.fault || buildFault({ exportName: "wasm_notices", exit: result.exit, errors: result.errors, at: this.clock() }),
        );
      }
      const notifyEntry = this.hostDir.contents.get("notify") || this.notifyFile;
      // The answer's own list, spread last: a change notice carries only the
      // notices recorded during this call, usually none.
      return {
        ...readNotice(decoder.decode(notifyEntry.data)),
        ...JSON.parse(decoder.decode(result.out)),
        exit: result.exit,
        errors: result.errors,
        events: result.events,
        fault: result.fault,
      };
    }

    // Extract OutboxMutations recorded after `excludeIds` on the active SQLite database.
    branchOutbox(excludeIds = []) {
      const result = this.call("wasm_branch_outbox", encoder.encode(JSON.stringify({ exclude_ids: excludeIds })));
      if (result.exit !== 0) {
        throw new WasmFaultError(
          result.fault || buildFault({ exportName: "wasm_branch_outbox", exit: result.exit, errors: result.errors, at: this.clock() }),
        );
      }
      return JSON.parse(decoder.decode(result.out));
    }

    // Safely replay extracted branch OutboxMutations onto the active (`main`) SQLite database.
    branchReplay(mutations, { conflict = "lww" } = {}) {
      this.notifyFile.data = new Uint8Array();
      this.hostDir.contents.set("notify", this.notifyFile);
      const result = this.call("wasm_branch_replay", encoder.encode(JSON.stringify({ mutations, conflict })));
      if (result.exit !== 0) {
        throw new WasmFaultError(
          result.fault || buildFault({ exportName: "wasm_branch_replay", exit: result.exit, errors: result.errors, at: this.clock() }),
        );
      }
      const parsed = JSON.parse(decoder.decode(result.out));
      const notifyEntry = this.hostDir.contents.get("notify") || this.notifyFile;
      return {
        ...parsed,
        ...readNotice(decoder.decode(notifyEntry.data)),
        exit: result.exit,
        errors: result.errors,
        events: result.events,
        fault: result.fault,
      };
    }

    syncState() {
      const result = this.call("wasm_cursor", new Uint8Array());
      const text = decoder.decode(result.out);
      const nextRelease = /next_release_ms=(\d+)/.exec(text);
      return {
        bootstrapped: result.exit === 0 && text.includes("bootstrap=ready"),
        cursor: result.exit === 0 ? Number(/cursor=(\d+)/.exec(text)?.[1] ?? 0) : 0,
        pending: result.exit === 0 ? Number(/pending=(\d+)/.exec(text)?.[1] ?? 0) : -1,
        held: result.exit === 0 ? Number(/held=(\d+)/.exec(text)?.[1] ?? 0) : 0,
        nextReleaseMs: result.exit === 0 && nextRelease ? Number(nextRelease[1]) : null,
        notices: result.exit === 0 ? Number(/notices=(\d+)/.exec(text)?.[1] ?? 0) : 0,
        // The name the server gave whoever this browser synced as, when it tells people apart.
        identity: result.exit === 0 ? (/identity=(\S+)/.exec(text)?.[1] ?? "") : "",
        exit: result.exit,
        errors: result.errors,
        events: result.events,
        fault: result.fault,
      };
    }
  };
}

function randomHex(bytes) {
  const buffer = new Uint8Array(bytes);
  if (globalThis.crypto?.getRandomValues) {
    globalThis.crypto.getRandomValues(buffer);
  } else {
    for (let i = 0; i < buffer.length; i++) buffer[i] = Math.floor(Math.random() * 256);
  }
  return [...buffer].map((byte) => byte.toString(16).padStart(2, "0")).join("");
}
