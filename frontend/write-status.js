// How a record's last local write stands, for a page in React:
//
//   const writes = useWriteStatuses("Note", notes.map((note) => note.id))
//   <WriteStatus status={writes.of(note.id)} writes={writes} amend={["title"]} />
//
// or for one record, `const write = useWriteStatus("Note", note.id)` with
// `write.status`. The first asks the local database once for the whole list.
// On a page with no local database there are no writes of its own to report,
// every status is "none" and nothing is asked.
import { createElement as h, useEffect, useMemo, useRef, useState } from "react"
import { SYNC_NOTICES_EVENT } from "./sync-notices.js"
import { NO_WRITE, createWriteStatusesStore, tellsOfWrites } from "./write-statuses.js"
import { local } from "./window.js"

const bridge = (input) => window.__spinel.call("notices", input)
const nowhere = async () => ({ ok: true, statuses: [] })

export function useWriteStatuses(recordType, ids) {
  const isLocal = local()
  const [, setState] = useState(null)
  const store = useMemo(
    () => createWriteStatusesStore({ recordType, call: isLocal ? bridge : nowhere, onChange: setState }),
    [recordType, isLocal],
  )

  useEffect(() => {
    if (!isLocal) return undefined
    const refresh = () => { store.refresh() }
    const heard = (event) => { if (tellsOfWrites(event?.detail?.name)) store.refresh() }
    window.addEventListener("instant-record:records-changed", refresh)
    window.addEventListener("instant-record:notification", heard)
    window.addEventListener(SYNC_NOTICES_EVENT, refresh)
    return () => {
      window.removeEventListener("instant-record:records-changed", refresh)
      window.removeEventListener("instant-record:notification", heard)
      window.removeEventListener(SYNC_NOTICES_EVENT, refresh)
      store.dispose()
    }
  }, [store, isLocal])

  const key = JSON.stringify(ids || [])
  useEffect(() => {
    if (isLocal) store.watch(JSON.parse(key))
  }, [store, isLocal, key])

  return {
    statuses: store.snapshot().statuses,
    error: store.snapshot().error,
    of: store.of,
    refresh: store.refresh,
    amend: store.amend,
    retry: store.retry,
    letGo: store.letGo,
  }
}

export function useWriteStatus(recordType, id) {
  const ids = useMemo(() => (id === null || id === undefined ? [] : [id]), [id])
  const writes = useWriteStatuses(recordType, ids)
  return {
    status: writes.of(id),
    error: writes.error,
    refresh: writes.refresh,
    amend: (overrides, shown) => writes.amend(id, overrides, shown),
    retry: () => writes.retry(id),
    letGo: () => writes.letGo(id),
  }
}

// Drawn beside the record. `writes` is either hook's answer. `amend` names the
// columns a person may change. A settled write is not shown without `settled`.
export function WriteStatus({ status = NO_WRITE, writes, amend = [], settled = false, className = "ir-write-status" }) {
  const form = useRef(null)
  // What is being amended stays as it was while it is, whatever the write does
  // meanwhile. It closes once it has been taken.
  const [draft, setDraft] = useState(null)
  const shown = ["held", "waiting", "returned"].includes(status.state) || (settled && status.state === "settled")
  if (!shown && !draft) return null

  const can = (action) => status.actions.includes(action)
  const does = (name, ...rest) => (writes?.of ? writes[name](status.record_id, ...rest) : writes?.[name](...rest))
  const editing = draft || status
  const fields = draft || can("amend") ? amend.filter((name) => name in editing.wrote && (editing.wrote[name] === null || typeof editing.wrote[name] !== "object")) : []
  const send = async (event) => {
    event.preventDefault()
    const typed = Object.fromEntries(new FormData(form.current))
    const changed = Object.fromEntries(Object.entries(typed).filter(([name, value]) => value !== String(editing.wrote[name] ?? "")))
    const reply = await does("amend", changed, editing.mutation_id)
    if (reply?.ok) setDraft(null)
  }

  return h("div", { className: `${className} ${className}--${status.state}`, "data-write-state": status.state, "data-write-id": status.record_id, "aria-live": "polite" },
    h("span", { className: `${className}__label` }, status.label),
    status.state === "returned" && status.reason && h("p", { className: `${className}__reason` }, status.reason),
    status.state === "returned" && h("dl", { className: `${className}__wrote` },
      Object.entries(status.wrote).map(([name, value]) => h("div", { key: name }, h("dt", null, name), h("dd", null, value === null ? "" : typeof value === "object" ? JSON.stringify(value) : String(value))))),
    status.state !== "returned" && status.returned > 0 && h("p", { className: `${className}__earlier` }, "An earlier change was not accepted."),
    writes?.error && h("p", { className: `${className}__error`, role: "alert" }, writes.error),
    h("div", { className: `${className}__actions` },
      fields.length > 0 && !draft && h("button", { type: "button", onClick: () => setDraft(status) }, "Amend"),
      draft && h("form", { ref: form, onSubmit: send },
        fields.map((name) => h("label", { key: name }, name, " ", h("textarea", { name, rows: 2, defaultValue: draft.wrote[name] ?? "" }))),
        h("button", { type: "submit" }, "Send"),
        h("button", { type: "button", onClick: () => setDraft(null) }, "Cancel")),
      can("retry") && h("button", { type: "button", onClick: () => does("retry") }, "Retry"),
      can("let_go") && h("button", { type: "button", onClick: () => does("letGo") }, status.state === "held" ? "Undo" : "Let go")))
}

export { NO_WRITE, createWriteStatusesStore }
