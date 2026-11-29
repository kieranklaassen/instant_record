// How writes stand, as plain state: no React here, so the tests import this
// file alone. write-status.js wraps it in hooks and a component.
//
// A status is what InstantRecord::WriteStatus#as_status says: { state, label,
// at, release_at, reason, wrote, actions, ... }. "settled" means the server
// accepted the write, and not that another client has seen it.

export const NO_WRITE = Object.freeze({
  state: "none", label: "", at: null, release_at: null, operation: "", mutation_id: "", kind: "",
  reason: "", reasons: [], wrote: {}, server_attributes: {}, queued: 0, returned: 0, actions: [],
})

// Beyond this, a browser's timer fires at once.
const MAX_TIMEOUT_MS = 2_147_483_647

// A controller for the records of one model. `call(input)` reaches the local
// database's "notices" bridge and answers a promise. One call reads them all.
export function createWriteStatusesStore({ recordType, call, onChange = () => {}, now = Date.now } = {}) {
  let ids = []
  let statuses = {}
  let error = null
  let timer = null
  let asked = 0
  let reading = 0

  const snapshot = () => ({ statuses, error })
  const of = (id) => statuses[String(id)] || NO_WRITE

  const clear = () => {
    clearTimeout(timer)
    timer = null
  }

  // A hold ends by the clock alone, with nothing to announce it.
  const schedule = () => {
    clear()
    const releases = Object.values(statuses)
      .filter((status) => status.state === "held" && status.release_at)
      .map((status) => Date.parse(status.release_at))
      .filter((at) => !Number.isNaN(at))
    if (!releases.length) return
    const wait = Math.max(Math.min(...releases) - now(), 0) + 50
    timer = setTimeout(refresh, Math.min(wait, MAX_TIMEOUT_MS))
  }

  const keep = (list) => {
    const next = { ...statuses }
    for (const status of list || []) next[status.record_id] = status
    statuses = Object.fromEntries(ids.filter((id) => next[id]).map((id) => [id, next[id]]))
    schedule()
  }

  async function refresh() {
    const turn = ++asked
    if (!ids.length) {
      clear()
      statuses = {}
      onChange(snapshot())
      return { ok: true, statuses: [] }
    }
    let reply
    reading++
    try {
      reply = await call({ action: "write_statuses", type: recordType, ids })
    } catch (failure) {
      reply = { ok: false, error: failure?.message || String(failure) }
    } finally {
      reading--
    }
    // A later question has been asked: its answer counts.
    if (turn !== asked) return reply
    if (reply?.ok) {
      error = null
      keep(reply.statuses)
    } else {
      error = reply?.error || "Could not read how the writes stand"
    }
    onChange(snapshot())
    return reply
  }

  // On the write that was shown, and on no later one: `shown` is its mutation_id.
  async function act(action, id, overrides = {}, shown = of(id).mutation_id) {
    asked++
    const overtaken = reading > 0
    let reply
    try {
      reply = await call({ action: `write_${action}`, type: recordType, id: String(id), mutation_id: shown || "", overrides })
    } catch (failure) {
      reply = { ok: false, error: failure?.message || String(failure) }
    }
    if (reply?.ok) {
      error = null
      keep(reply.statuses)
    } else {
      error = reply?.error || "The write could not be changed"
      // The read this overtook is not counted, and nothing else will ask again.
      const said = error
      if (overtaken) await refresh()
      error = said
    }
    onChange(snapshot())
    return reply
  }

  return {
    snapshot,
    of,
    refresh,
    // Which records to ask about. The same ones again ask nothing.
    watch(next) {
      const list = [...new Set((next || []).filter((id) => id !== null && id !== undefined && id !== "").map(String))]
      if (list.length === ids.length && list.every((id, i) => id === ids[i])) return Promise.resolve({ ok: true })
      ids = list
      return refresh()
    },
    amend: (id, overrides, shown) => act("amend", id, overrides, shown),
    retry: (id) => act("retry", id),
    letGo: (id) => act("let_go", id),
    // What was watched is asked about anew by the next `watch`.
    dispose() {
      asked++
      ids = []
      clear()
    },
  }
}

// Whether an event from the runtime may have changed how a write stands. An
// acknowledgement changes no record, so it is told by the sync pass's own
// notification.
export const tellsOfWrites = (name) => name === "drain.instant_record" || name === "poison_pill.instant_record"
