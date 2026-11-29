import { mountBranchPreview } from "./branch-preview.js";
import { affectsReads, mergeReads } from "./changes.js";
import { extractHeaders, hasHeader, headerValue } from "./http-headers.js";
import { isLocalRoute, parseManifest } from "./manifest.js";
import { watchRelease } from "./release-updates.js";
import { isLocalUrl } from "./server-request.js";
import { resolveSyncContext } from "./sync-context.js";
import { OPEN_FORM, OPEN_FORM_HOLDER, showFailure, watchWriteStates } from "./write-states.js";
import workerUrl from "./worker.js?worker&url";
const manifest = parseManifest(import.meta.env.VITE_MANIFEST);
let releaseRequired;
// The database this page shared is not the one open now (shared-database.js).
let databaseGone = false;
let changedEarly = false;
// A built shell has already started the worker from its first inline script (WasmBuild#inject_preloads).
const worker = window.__worker || new Worker(workerUrl, { type: "module" });
// A worker that cannot load answers nothing, so the boot would wait forever behind "Loading…".
worker.addEventListener("error", event => {
  const loading = document.getElementById("instant-record-loading");
  if (loading) loading.textContent = "The app could not start. Reload to try again. " + (event.message || "");
});
const waiting = new Map();
let nextId = 1;
let historyFill = null;
let syncNotices = [];
const faults = [];
const notifications = [];
let circuitState = { state: "closed" };

function renderFaultBanner(detail) {
  if (typeof document === "undefined" || !document.body) return;
  const { fault, circuit, traceAvailable } = detail;
  const isDev = import.meta.env.DEV || location.hostname === "localhost" || location.hostname === "127.0.0.1";
  if (!isDev && circuit?.state !== "open") return;

  let banner = document.getElementById("instant-record-fault-banner");
  if (!banner) {
    banner = document.createElement("div");
    banner.id = "instant-record-fault-banner";
    banner.setAttribute("role", "alert");
    banner.style.cssText =
      "position:fixed;bottom:12px;right:12px;z-index:2147483647;max-width:480px;background:#1f1113;color:#fde8e8;" +
      "border:1px solid #f87171;border-radius:8px;padding:12px 14px;font:13px/1.45 ui-monospace,SFMono-Regular,Menlo,monospace;" +
      "box-shadow:0 8px 24px rgba(0,0,0,0.45);";
    document.body.appendChild(banner);
  }

  const stderrLines = (fault?.errors || []).slice(0, 6).join("\n");
  const title = circuit?.state === "open"
    ? `InstantRecord circuit breaker OPEN (${fault?.exportName || "wasm"})`
    : `InstantRecord WASM fault (${fault?.exportName || "wasm"})`;

  banner.replaceChildren();
  const heading = document.createElement("div");
  heading.style.cssText = "font-weight:700;color:#fca5a5;margin-bottom:6px;";
  heading.textContent = title;
  banner.appendChild(heading);

  const summary = document.createElement("div");
  summary.textContent = `${fault?.message || "Unknown fault"} (exit=${fault?.exit})`;
  banner.appendChild(summary);

  if (stderrLines) {
    const pre = document.createElement("pre");
    pre.style.cssText = "margin:8px 0 0;padding:8px;background:#11090a;border-radius:4px;overflow:auto;max-height:140px;white-space:pre-wrap;font-size:12px;";
    pre.textContent = stderrLines;
    banner.appendChild(pre);
  }

  const actions = document.createElement("div");
  actions.style.cssText = "display:flex;gap:8px;margin-top:10px;";

  if (circuit?.state === "open") {
    const resetBtn = document.createElement("button");
    resetBtn.type = "button";
    resetBtn.textContent = "Reset runtime";
    resetBtn.style.cssText = "background:#dc2626;color:#fff;border:0;border-radius:4px;padding:4px 10px;cursor:pointer;font:inherit;";
    resetBtn.onclick = () => {
      window.__spinel.resetCircuit().then(() => banner.remove());
    };
    actions.appendChild(resetBtn);
  }

  if (traceAvailable) {
    const traceBtn = document.createElement("button");
    traceBtn.type = "button";
    traceBtn.textContent = "Download .irtrace";
    traceBtn.style.cssText = "background:#374151;color:#fff;border:0;border-radius:4px;padding:4px 10px;cursor:pointer;font:inherit;";
    traceBtn.onclick = () => window.__spinel.trace.download();
    actions.appendChild(traceBtn);
  }

  const dismissBtn = document.createElement("button");
  dismissBtn.type = "button";
  dismissBtn.textContent = "Dismiss";
  dismissBtn.style.cssText = "background:transparent;color:#fca5a5;border:1px solid #7f1d1d;border-radius:4px;padding:4px 10px;cursor:pointer;font:inherit;margin-left:auto;";
  dismissBtn.onclick = () => banner.remove();
  actions.appendChild(dismissBtn);

  banner.appendChild(actions);
}

worker.onmessage = (event) => {
  const { id, result, error, type } = event.data;
  if (type === "release_required") return releaseRequired?.();
  if (type === "instant_record.database_lost") {
    window.__spinel.databaseLost = true;
    return;
  }
  if (type === "instant_record.database_gone") {
    if (databaseGone) return;
    databaseGone = true;
    window.location.reload();
    // Whatever is drawn meanwhile may have stopped that load.
    setInterval(() => window.location.reload(), 2000);
    return;
  }
  if (type === "storage_upgrade_blocked") {
    document.body.textContent = "Close or reload other tabs running the previous version of this app. Your saved changes will be kept.";
    return;
  }
  if (type === "instant_record.fault") {
    const detail = {
      fault: event.data.fault,
      circuit: event.data.circuit,
      trippedNow: !!event.data.trippedNow,
      traceAvailable: !!event.data.traceAvailable,
    };
    circuitState = detail.circuit || circuitState;
    faults.push(detail.fault);
    if (faults.length > 50) faults.shift();
    if (window.__spinel) {
      window.__spinel.lastFault = detail.fault;
      window.__spinel.circuit = circuitState;
    }
    console.error("[instant_record] WASM fault:", detail.fault, detail.circuit);
    window.dispatchEvent(new CustomEvent("instant-record:fault", { detail }));
    renderFaultBanner(detail);
    return;
  }
  if (type === "instant_record.circuit") {
    circuitState = event.data.circuit || circuitState;
    if (window.__spinel) window.__spinel.circuit = circuitState;
    window.dispatchEvent(new CustomEvent("instant-record:circuit", { detail: circuitState }));
    return;
  }
  if (type === "instant_record.notification") {
    const note = {
      name: event.data.name,
      payload: event.data.payload,
      durationMs: event.data.durationMs,
      exportName: event.data.exportName,
      at: event.data.at,
    };
    notifications.push(note);
    if (notifications.length > 150) notifications.shift();
    window.dispatchEvent(new CustomEvent("instant-record:notification", { detail: note }));
    if (marks.rendered) {
      writeStates.heard(note.name);
      writeStates.drawn();
    }
    return;
  }
  if (type === "instant_record.role") {
    if (window.__spinel) window.__spinel.role = event.data.role;
    return;
  }
  if (type === "instant_record.history") {
    // How much of the model's history the local database holds: { done, full, rows }.
    historyFill = event.data.state;
    if (window.__spinel) window.__spinel.history = historyFill;
    window.dispatchEvent(new CustomEvent("instant-record:history", { detail: historyFill }));
    return;
  }
  if (type === "instant_record.sync_notices") {
    syncNotices = Array.isArray(event.data.notices) ? event.data.notices : [];
    if (window.__spinel) window.__spinel.notices = syncNotices;
    window.dispatchEvent(new CustomEvent("instant-record:sync-notices", { detail: { notices: syncNotices } }));
    return;
  }
  if (type === "instant_record.branch") {
    if (window.__spinel) window.__spinel.branchState = event.data.state;
    window.dispatchEvent(new CustomEvent("instant-record:branch-changed", { detail: event.data.state }));
    return;
  }
  if (type === "records_changed") {
    if (event.data.reads) {
      if (window.__spinel) window.__spinel.reads = event.data.reads;
    }
    if (marks.rendered) recordsChanged(event.data.changes, event.data.reads);
    return;
  }
  const entry = waiting.get(id);
  if (!entry) return;
  waiting.delete(id);
  error ? entry.reject(new Error(error)) : entry.resolve(result);
};
const call = (type, payload) => new Promise((resolve, reject) => {
  const id = nextId++;
  waiting.set(id, { resolve, reject });
  worker.postMessage({ id, type, payload });
});

const traceApi = {
  enable(options = {}) {
    try { sessionStorage.setItem("instant_record.trace", "1"); } catch {}
    return call("instant_record.trace.configure", { ...options, enabled: true });
  },
  disable() {
    try { sessionStorage.removeItem("instant_record.trace"); } catch {}
    return call("instant_record.trace.configure", { enabled: false });
  },
  status() {
    return call("instant_record.trace.status");
  },
  clear() {
    return call("instant_record.trace.clear");
  },
  export(options = {}) {
    return call("instant_record.trace.export", options);
  },
  async download(filename = null, options = {}) {
    const trace = await traceApi.export(options);
    const name = filename || `instant-record-${new Date().toISOString().replace(/[:.]/g, "-")}.irtrace`;
    const blob = new Blob([JSON.stringify(trace, null, 2)], { type: "application/json" });
    const url = URL.createObjectURL(blob);
    const link = document.createElement("a");
    link.href = url;
    link.download = name;
    link.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
    return trace;
  },
};

const initialContext = resolveSyncContext(location.href);
const initialStorageKey = initialContext ? initialContext.storageKey : "";
const marks = { start: performance.now() };
// Where the sync server is and who this browser is to it, for a page that asks it for
// something itself: the bytes of a record that declares sync_file (frontend/files.js).
const syncEndpoint = import.meta.env.VITE_SYNC_ENDPOINT || "/instant_record";
const branchApi = {
  fork: (name) => call("branch.create", { name }),
  status: () => call("branch.status"),
  approve: (options = {}) => call("branch.approve", options),
  discard: () => call("branch.discard"),
};
window.__spinel = {
  marks,
  call,
  worker,
  history: historyFill,
  reads: null,
  notices: syncNotices,
  sourceVersion: import.meta.env.VITE_SOURCE_VERSION,
  endpoint: syncEndpoint,
  scope: syncScope(),
  manifest,
  branch: branchApi,
  branchState: { active: false },
  faults,
  lastFault: null,
  circuit: circuitState,
  notifications,
  // The app around this page changed the records it shares with it.
  changed: () => {
    // What the page has read by now may be older than the change.
    if (!marks.rendered) {
      changedEarly = true;
      return;
    }
    recordsChanged(null);
    // Nor do a page's own scripts listen from the moment it is drawn.
    if (performance.now() - marks.rendered < 2000) setTimeout(() => recordsChanged(null), 2000);
    // A visit under way may have read what it draws before the change.
    if (window.Turbo?.session?.navigator?.currentVisit) setTimeout(() => recordsChanged(null), 500);
  },
  resetCircuit: () => call("instant_record.reset_circuit"),
  trace: traceApi,
};

// Restore the switches before even the first bootstrap can reach Rails.
try {
  const ui = JSON.parse(sessionStorage.getItem("instant_record.inspector"));
  if (ui) worker.postMessage({
    type: "instant_record.simulate",
    settings: { offline: !!ui.offline, latencyMs: ui.slow ? 2000 : 0 },
  });
} catch { /* Storage may be unavailable. */ }

function traceOptIn() {
  try {
    if (new URLSearchParams(location.search).get("irtrace") === "1") return true;
    return sessionStorage.getItem("instant_record.trace") === "1";
  } catch {
    return false;
  }
}

// Static assets, service worker, release/island manifests, same-origin sync/file
// endpoints, and non-island routes go straight to the network rather than Wasm.
const isLocal = (url, method = null) => isLocalUrl(url, location.origin, syncEndpoint) && isLocalRoute(manifest, url.pathname, method, syncEndpoint);

// One page request; the worker follows the app's redirects and returns the final answer.
const appRequest = (method, path, body, contentType, headers) =>
  call("navigate", { method, path, body, contentType, headers });

const encodeFormData = (form) => {
  const fields = new URLSearchParams();
  for (const [name, value] of form.entries()) if (typeof value === "string") fields.append(name, value);
  return fields.toString();
};

const defaultBrowserHeaders = ({ referrer = location.href, referrerPolicy = "" } = {}) => {
  const headers = { Host: location.host };
  if (location.protocol === "https:") headers["X-Forwarded-Proto"] = "https";
  if (referrer && referrerPolicy !== "no-referrer") headers.Referer = referrer;
  return headers;
};

const withBrowserHeaders = (headers, options) => {
  const merged = { ...headers };
  for (const [name, value] of Object.entries(defaultBrowserHeaders(options))) {
    if (!hasHeader(merged, name)) merged[name] = value;
  }
  return merged;
};

async function parseFetchInput(input, init, { binary = true } = {}) {
  const isUrlInput = typeof input === "string" || input instanceof URL;
  let method;
  let body;
  let contentType;
  let redirect;
  let requestHeaders;

  if (isUrlInput) {
    method = (init?.method || "GET").toUpperCase();
    redirect = init?.redirect || "follow";
    requestHeaders = withBrowserHeaders(extractHeaders(init?.headers), { referrerPolicy: init?.referrerPolicy });
    contentType = headerValue(init?.headers, "content-type");
    if (method !== "GET" && method !== "HEAD" && init?.body != null) {
      const raw = init.body;
      if (raw instanceof FormData) {
        body = encodeFormData(raw);
        contentType = "application/x-www-form-urlencoded";
      } else if (raw instanceof URLSearchParams) {
        body = raw.toString();
        contentType = "application/x-www-form-urlencoded";
      } else if (typeof raw === "string") {
        body = raw;
      } else {
        const res = new Response(raw);
        body = binary ? new Uint8Array(await res.arrayBuffer()) : await res.text();
      }
    }
  } else {
    const request = init ? new Request(input, init) : input.clone();
    method = request.method.toUpperCase();
    redirect = request.redirect;
    requestHeaders = withBrowserHeaders(extractHeaders(request.headers), { referrerPolicy: request.referrerPolicy });
    contentType = request.headers.get("content-type") || undefined;
    if (method !== "GET" && method !== "HEAD") {
      if (contentType && contentType.startsWith("multipart/form-data")) {
        body = encodeFormData(await request.formData());
        contentType = "application/x-www-form-urlencoded";
      } else {
        body = binary ? new Uint8Array(await request.arrayBuffer()) : await request.text();
      }
    }
  }
  return { method, body, contentType, redirect, requestHeaders };
}

// The same seam a service worker's fetch handler is, from inside the page.
const networkFetch = window.fetch.bind(window);
window.fetch = async (input, init) => {
  const isUrlInput = typeof input === "string" || input instanceof URL;
  const url = isUrlInput ? new URL(input, location.href) : new URL(input.url);
  if (url.origin === location.origin && url.searchParams.has("instant_record_network")) {
    const { method, body, contentType } = await parseFetchInput(input, init, { binary: false });
    const response = await call("serverRequest", { path: url.pathname + url.search, method, body, contentType });
    if (!response.status) throw new TypeError("Sync server unreachable");
    const responseHeaders = response.contentType ? { "Content-Type": response.contentType } : {};
    return new Response(response.text || null, { status: response.status, headers: responseHeaders });
  }
  const requestMethod = isUrlInput
    ? (init?.method || "GET").toUpperCase()
    : (init?.method || input.method || "GET").toUpperCase();
  if (!isLocal(url, requestMethod)) return networkFetch(input, init);

  const { method, body, contentType, redirect, requestHeaders } = await parseFetchInput(input, init, { binary: true });
  const path = url.pathname + url.search;

  if (redirect === "manual") {
    // The demo's controllers post with redirect: "manual" and only need to know it went through.
    const result = await call("request", { method, path, body, contentType, headers: requestHeaders });
    const ok = result.status < 400;
    return new Response(null, { status: ok ? 200 : result.status });
  }
  const { result, redirected, finalPath } = await appRequest(method, path, body, contentType, requestHeaders);
  if ((method === "GET" || redirected) && result.reads) {
    const finalParams = new URL(finalPath, location.origin).searchParams;
    const partial = hasHeader(requestHeaders, "x-inertia-partial-data") || finalParams.has("fragment");
    window.__spinel.reads = partial ? mergeReads(window.__spinel.reads, result.reads) : result.reads;
  }
  const headers = result.headers.filter(([name]) => !/^(content-length|transfer-encoding)$/i.test(name));
  // The socket server adds this default when it writes a response; the reactor entry skips that
  // writer, and without it Turbo treats the page as a download and falls back to a full load.
  if (!headers.some(([name]) => name.toLowerCase() === "content-type")) headers.push(["Content-Type", "text/html; charset=utf-8"]);
  const response = new Response(result.body, { status: result.status, headers });
  if (typeof result.body === "string") {
    const bodyText = result.body;
    response.text = () => Promise.resolve(bodyText);
  }
  Object.defineProperty(response, "url", { value: new URL(finalPath, location.origin).href });
  Object.defineProperty(response, "redirected", { value: redirected });
  return response;
};

// The gem's worker posts records_changed to its clients; the demo's layout turns that
// into this window event for pages that refresh in place, and redraws the rest when
// the changed rows affect the tables/partitions this page read.
// `changes` lists structured row deltas { type, id, op, changed_columns, attrs }, or
// is null when the sync pass could not list them (wildcard).
function recordsChanged(changes, reads) {
  const effectiveReads = reads ?? window.__spinel?.reads ?? null;
  if (document.querySelector("[data-instant-refresh]")) {
    window.dispatchEvent(new CustomEvent("instant-record:records-changed", {
      detail: { changes: changes || null, reads: effectiveReads },
    }));
  } else if (affectsReads(changes, effectiveReads)) {
    redraw();
  }
}

// A page with no refresh of its own is drawn again from the local database. Where Turbo drew
// the page, Turbo draws it again in place: a visit to the address it is on, answered by the
// app in this browser. A whole reload would start the app again, after every write the page
// itself made. Turbo refreshes nothing while a visit is under way, so this waits for its end.
function redraw() {
  const turbo = window.Turbo?.session;
  if (!turbo?.refresh) return window.location.reload();
  if (turbo.navigator.currentVisit) return document.addEventListener("turbo:load", () => setTimeout(redraw, 0), { once: true });
  // Morphed, so the scroll stays where it is, and the field being typed in is left out of the
  // morph: the page as the app draws it has that field empty, and the letters are the person's.
  redrawing = true;
  setTimeout(() => { redrawing = false; }, 2000);
  turbo.refresh(document.baseURI, { method: "morph", scroll: "preserve" });
}

// A page that shows how a write stands follows it to its end.
const writeStates = watchWriteStates({ redraw: () => recordsChanged(null, null) });
function bindWriteStates() {
  document.addEventListener("turbo:load", writeStates.drawn);
  document.addEventListener("turbo:render", writeStates.drawn);
  document.addEventListener("toggle", writeStates.toggled, true);
  writeStates.drawn();
}

let redrawing = false;
function keepTyping(event) {
  const field = event.target;
  // Nor is a write being amended taken from under the person.
  if (field.matches?.(OPEN_FORM_HOLDER) && field.querySelector(OPEN_FORM)) return event.preventDefault();
  if (redrawing && field === document.activeElement && field.matches?.("input, textarea, select, [contenteditable]")) event.preventDefault();
}

// The shell began compiling the module before this script loaded; pass it on, and ask for the
// current page in the same message so boot and first render are one round trip.
// Who this browser is to the sync server, for models that declare sync_scope. Every tab of
// the browser shares it. Where storage is refused, the token lasts for this page.
function syncScope() {
  const key = "instant_record.sync_scope";
  try {
    const saved = localStorage.getItem(key);
    if (saved) return saved;
    const token = crypto.randomUUID();
    localStorage.setItem(key, token);
    return localStorage.getItem(key) || token;
  } catch {
    return crypto.randomUUID();
  }
}

// A form the app in this browser answers is drawn in the task its answer arrives in. Turbo would
// visit the page the app redirected to and wait a frame before it drew it, and the app has
// answered long before that frame. So the answer's page is morphed into this one at once, and
// the change is on screen at the next paint: the time a page takes to draw a guess, and this
// is no guess. A form that asks Turbo for something of its own (a frame, a stream, a question
// first) is left to Turbo, and so is an answer that is another page.
async function submitInPlace(event) {
  const turbo = window.Turbo;
  const form = event.target;
  const button = event.submitter;
  if (!turbo?.morphBodyElements || event.defaultPrevented || !(form instanceof HTMLFormElement)) return;
  const asks = (name) => button?.hasAttribute(name) || form.hasAttribute(name);
  if (["data-turbo-frame", "data-turbo-stream", "data-turbo-confirm", "data-turbo-action", "data-turbo-method"].some(asks)) return;
  if (form.closest("turbo-frame, [data-turbo='false']") || button?.dataset.turbo === "false") return;
  const target = button?.getAttribute("formtarget") || form.target;
  const url = new URL(button?.getAttribute("formaction") || form.action, location.href);
  const posted = (button?.getAttribute("formmethod") || form.method).toUpperCase();
  if (posted !== "POST" || url.searchParams.has("instant_record_network") || (target && target !== "_self")) return;
  const fields = new FormData(form, button || undefined);
  const method = String(fields.get("_method") || posted).toUpperCase();
  if (!isLocal(url, method) || [...fields.values()].some(value => value instanceof File && value.name)) return;
  event.preventDefault();

  // Through the page's fetch, as Turbo's own submission goes: whatever watches that sees this.
  const answer = await window.fetch(url, { method, body: encodeFormData(fields),
    headers: { "Content-Type": "application/x-www-form-urlencoded" } });
  const type = answer.headers.get("content-type") || "";
  const body = await answer.text();
  const path = new URL(answer.url).pathname + new URL(answer.url).search;
  if (type.includes("turbo-stream")) return turbo.renderStreamMessage(body);
  if (answer.redirected && path !== location.pathname + location.search) return turbo.visit(path);
  // A write that could not be changed says why beside its form, which keeps what was typed.
  if (answer.status === 422 && form.dataset.writeAction) return showFailure(form, body);
  form.closest("details")?.removeAttribute("open");
  if (!type.includes("html")) return redraw();

  // The page as the app draws it has the form's fields as new. What the person typed into the
  // field they are in since the press is theirs, and is put back after the morph.
  const field = document.activeElement;
  const sent = field?.form === form ? fields.get(field.name) : null;
  const typed = typeof sent === "string" ? field.value : null;
  turbo.morphBodyElements(document.body, new DOMParser().parseFromString(body, "text/html").body);
  if (typed !== null && typed !== sent && typed.startsWith(sent) && field.isConnected) field.value = typed.slice(sent.length);
}

function reportVisibility() {
  worker.postMessage({ type: "instant_record.visibility", visible: document.visibilityState !== "hidden" });
}
function reportPageHide(event) {
  try { worker.postMessage({ type: "instant_record.pagehide", persisted: !!event.persisted }); } catch {}
}
function reportPageShow(event) {
  if (event.persisted) {
    worker.postMessage({ type: "instant_record.pageshow", visible: document.visibilityState !== "hidden" });
  }
}
function bindVisibility() {
  document.addEventListener("visibilitychange", reportVisibility);
  window.addEventListener("pagehide", reportPageHide);
  window.addEventListener("pageshow", reportPageShow);
  reportVisibility();
}

// One async function, since the built shell is a classic script (vite.config.js) and cannot
// await at its top level.
async function openApp() {
  const boot = await call("boot", {
    module: await window.__wasm,
    path: location.pathname + location.search,
    scope: syncScope(),
    visible: document.visibilityState !== "hidden",
    headers: defaultBrowserHeaders({ referrer: document.referrer }),
    trace: traceOptIn(),
  }).catch(error => {
    document.body.textContent = "The app could not open this release. Your saved database was kept. " + error.message;
    throw error;
  });
  if (window.__spinel) {
    window.__spinel.role = boot.role;
    window.__spinel.storage = boot.storageMode;
    if (boot.circuit) window.__spinel.circuit = circuitState = boot.circuit;
  }
  marks.booted = performance.now();
  marks.compileMs = window.__wasmMs ?? boot.compileMs;
  if (boot.first) {
    const { result, finalPath } = boot.first;
    if (result.reads) window.__spinel.reads = result.reads;
    marks.firstResponse = performance.now();
    marks.firstRequestMs = result.ms;
    marks.firstStatus = result.status;
    if (finalPath !== location.pathname + location.search) history.replaceState(null, "", finalPath);
    // Hand the document to the app's own page: its importmap, Turbo and Stimulus take over from here.
    document.open();
    document.write(result.status === 200 ? result.body : `<pre>${result.status}\n${(result.errors || []).join("\n")}</pre>`);
    document.close();
    bindVisibility();
    bindWriteStates();
    document.addEventListener("turbo:before-morph-element", keepTyping);
    document.addEventListener("turbo:render", () => { redrawing = false; });
    document.addEventListener("submit", submitInPlace);
  } else if (window.__spinel.lastFault) {
    renderFaultBanner({ fault: window.__spinel.lastFault, circuit: window.__spinel.circuit, traceAvailable: traceOptIn() });
  }
  document.addEventListener("turbo:before-visit", event => {
    const destination = new URL(event.detail.url, location.href);
    const next = resolveSyncContext(event.detail.url);
    if ((next ? next.storageKey : "") !== initialStorageKey || !isLocal(destination, "GET")) {
      event.preventDefault();
      location.assign(event.detail.url);
    }
  });

  marks.rendered = performance.now();
  // The app around this page, if there is one, hears that it was drawn.
  window.instantRecordHybrid?.gather();
  if (changedEarly) setTimeout(() => window.__spinel.changed(), 0);
  if (window.__spinel.lastFault) {
    renderFaultBanner({ fault: window.__spinel.lastFault, circuit: window.__spinel.circuit, traceAvailable: traceOptIn() });
  }

  // Turbo and Stimulus handle their own forms first. An ordinary Rails form still
  // submits locally in apps without either library.
  async function submitLocalForm(event) {
    if (event.defaultPrevented || !(event.target instanceof HTMLFormElement)) return;
    const form = event.target;
    const button = event.submitter;
    const target = button?.getAttribute("formtarget") || form.target;
    const url = new URL(button?.getAttribute("formaction") || form.action, location.href);
    const method = (button?.getAttribute("formmethod") || form.method).toUpperCase();
    if (!isLocal(url, method) || url.searchParams.has("instant_record_network") || method !== "POST" || (target && target !== "_self")) return;
    event.preventDefault();
    const fields = new FormData(form, button || undefined);
    const file = [...fields.values()].find(value => value instanceof File && value.name);
    if (file) {
      window.alert("This compiled runtime does not support file uploads.");
      return;
    }
    const response = await appRequest(
      method,
      url.pathname + url.search,
      encodeFormData(fields),
      "application/x-www-form-urlencoded",
      withBrowserHeaders({ Accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8" }),
    );
    if (response.result.status < 400 && response.redirected) {
      location.assign(response.finalPath);
      return;
    }
    if (databaseGone) return window.location.reload();
    const html = response.result.status >= 400 ? (response.result.body || "<p>Request failed</p>") : response.result.body;
    if (response.result.reads) window.__spinel.reads = response.result.reads;
    document.open();
    document.write(html);
    document.close();
    window.addEventListener("submit", submitLocalForm);
    bindVisibility();
    bindWriteStates();
    window.dispatchEvent(new Event("instant-record:dom-written"));
  }
  window.addEventListener("submit", submitLocalForm);
  mountBranchPreview(branchApi);
  releaseRequired = watchRelease(networkFetch, import.meta.env.VITE_SOURCE_VERSION, () => waiting.size > 0 || !!window.__spinel?.branchState?.active);

  // Resource Timing distinguishes a cached module from a network response and gives
  // compressed and decoded byte counts without downloading the module a second time.
  const resource = performance.getEntriesByName(new URL(import.meta.env.VITE_WASM_URL, location.origin).href).at(-1);
  if (resource?.decodedBodySize && boot.first) {
    const cached = resource.transferSize === 0;
    const compileEnd = window.__wasmStart + marks.compileMs;
    const ledger = { at: Date.now(), totalMs: marks.rendered - boot.first.result.ms, entries: [
      { phase: "bundle", ms: resource.responseEnd - resource.startTime, bytes: resource.decodedBodySize,
        wireBytes: cached ? 0 : resource.encodedBodySize, cached },
      { phase: "compile", ms: Math.max(0, compileEnd - resource.responseEnd) },
      { phase: "sqlite", ms: boot.storageMs }, { phase: "vm", ms: boot.runtimeMs },
      { phase: "schema", ms: boot.bootstrapMs }, { phase: "render", ms: boot.first.result.ms },
      ...(boot.shell ? [{ phase: "shell", ms: boot.shell.ms, bytes: boot.shell.bytes }] : []),
    ] };
    window.__spinel.ledger = ledger;
    try { localStorage.setItem("instant_record.compiled.boot." + (cached ? "cache" : "network"), JSON.stringify(ledger)); } catch {}
  }
}
openApp();
