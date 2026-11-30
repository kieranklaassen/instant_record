import assert from "node:assert/strict"
import { test } from "node:test"
import { affectsReads, applyRowDeltas, createLiveTransport, filterChanges, patchProp } from "./live.js"

function withFakeWindow(run) {
  const prevWindow = globalThis.window
  const prevNavigatorDesc = Object.getOwnPropertyDescriptor(globalThis, "navigator")
  const prevCustomEvent = globalThis.CustomEvent
  const listeners = new Map()

  globalThis.window = {
    __spinel: { reads: null },
    addEventListener(name, fn) {
      if (!listeners.has(name)) listeners.set(name, new Set())
      listeners.get(name).add(fn)
    },
    removeEventListener(name, fn) {
      listeners.get(name)?.delete(fn)
    },
    dispatchEvent(event) {
      for (const fn of [...(listeners.get(event.type) || [])]) fn(event)
      return true
    },
  }
  Object.defineProperty(globalThis, "navigator", { value: { onLine: true }, configurable: true })
  globalThis.CustomEvent = class FakeCustomEvent {
    constructor(type, init = {}) {
      this.type = type
      this.detail = init.detail
    }
  }

  try {
    return run(globalThis.window)
  } finally {
    globalThis.window = prevWindow
    if (prevNavigatorDesc) Object.defineProperty(globalThis, "navigator", prevNavigatorDesc)
    else delete globalThis.navigator
    globalThis.CustomEvent = prevCustomEvent
  }
}

test("filterChanges skips unaffected models/tables and unaffected partitions", () => {
  const reads = {
    tables: ["mail_entries"],
    models: ["MailEntry"],
    partitions: { MailEntry: { mailbox_id: ["support"] } },
  }

  assert.deepEqual(
    filterChanges(
      [{ type: "Issue", id: "1", op: "create", changed_columns: ["title"], attrs: { id: "1", title: "Bug" } }],
      { model: "MailEntry", reads },
    ),
    [],
  )

  assert.deepEqual(
    filterChanges(
      [{ type: "MailEntry", id: "2", op: "update", changed_columns: ["subject"], attrs: { id: "2", mailbox_id: "billing", subject: "Invoice" } }],
      { model: "MailEntry", reads },
    ),
    [],
  )

  const matching = [{ type: "MailEntry", id: "3", op: "update", changed_columns: ["subject"], attrs: { id: "3", mailbox_id: "support", subject: "Help" } }]
  assert.deepEqual(filterChanges(matching, { model: "MailEntry", reads }), matching)

  // Partition column moved -> never skipped
  const moved = [{ type: "MailEntry", id: "4", op: "update", changed_columns: ["mailbox_id"], attrs: { id: "4", mailbox_id: "billing" } }]
  assert.deepEqual(filterChanges(moved, { model: "MailEntry", reads }), moved)

  // Wildcard -> null
  assert.equal(filterChanges(null, { model: "MailEntry", reads }), null)
})

test("affectsReads respects empty reads, matching tables, and partition keys", () => {
  const delta = [{ type: "Issue", id: "1", op: "create", changed_columns: ["title"], attrs: { id: "1", title: "New" } }]
  assert.equal(affectsReads(delta, { tables: [], models: [], partitions: {} }), false)
  assert.equal(affectsReads(delta, { tables: ["issues"], models: ["Issue"], partitions: {} }), true)
  assert.equal(affectsReads(null, { tables: [], models: [], partitions: {} }), true)
})

test("applyRowDeltas patches create, update, and destroy while preserving untouched row identity", () => {
  const first = { id: "1", title: "One", done: false }
  const second = { id: "2", title: "Two", done: false }
  const rows = [first, second]

  const result = applyRowDeltas(rows, [
    { type: "Issue", id: "2", op: "update", changed_columns: ["done"], attrs: { id: "2", done: true } },
    { type: "Issue", id: "3", op: "create", changed_columns: ["id", "title", "done"], attrs: { id: "3", title: "Three", done: false } },
    { type: "Issue", id: "1", op: "destroy", changed_columns: [], attrs: { id: "1" } },
  ])

  assert.equal(result.patched, true)
  assert.equal(result.changed, true)
  assert.deepEqual(result.rows, [
    { id: "3", title: "Three", done: false },
    { id: "2", title: "Two", done: true },
  ])

  // Untouched row keeps identical reference when another row updates
  const stay = { id: "10", title: "Stay" }
  const edit = { id: "11", title: "Before" }
  const partial = applyRowDeltas([stay, edit], [
    { type: "Issue", id: "11", op: "update", changed_columns: ["title"], attrs: { id: "11", title: "After" } },
  ])
  assert.equal(partial.patched, true)
  assert.equal(partial.rows[0], stay)
  assert.notEqual(partial.rows[1], edit)
  assert.equal(partial.rows[1].title, "After")
})

test("applyRowDeltas falls back cleanly on omitted large columns or disallowed ops", () => {
  const rows = [{ id: "1", title: "Old", body: "Short" }]

  // Body changed but was omitted from attrs (over MAX_ATTR_BYTES) -> must reload
  const truncated = applyRowDeltas(rows, [
    { type: "Issue", id: "1", op: "update", changed_columns: ["body"], attrs: { id: "1" } },
  ])
  assert.deepEqual(truncated, { patched: false, reason: "incomplete_attrs" })

  // allowCreate: false -> reload on create, patch on update
  const blocked = applyRowDeltas(rows, [
    { type: "Issue", id: "2", op: "create", changed_columns: ["id", "title"], attrs: { id: "2", title: "New" } },
  ], { allowCreate: false })
  assert.deepEqual(blocked, { patched: false, reason: "create_disallowed" })
})

test("patchProp supports windowed { rows, more, limit } props", () => {
  const prop = { rows: [{ id: "1", title: "A" }], more: true, limit: 50 }
  const patched = patchProp(prop, [
    { type: "Issue", id: "1", op: "update", changed_columns: ["title"], attrs: { id: "1", title: "B" } },
  ])
  assert.equal(patched.patched, true)
  assert.deepEqual(patched.value, { rows: [{ id: "1", title: "B" }], more: true, limit: 50 })
})

test("createLiveTransport skips unaffected reloads, applies surgical patchers, and falls back when unpatchable", () => {
  withFakeWindow((win) => {
    const channel = { name: "instant_record", type: "local" }
    const reloaded = []
    const skipped = []
    let prop = { rows: [{ id: "m-1", subject: "Before", mailbox_id: "support" }], more: false, limit: 50 }

    const transport = createLiveTransport({
      onSkip: (info) => skipped.push(info),
    })

    const unpatch = transport.registerPatcher("MailEntry", (deltas, helpers) => {
      const res = helpers.patchProp(prop, deltas)
      if (!res.patched) return false
      prop = res.value
      return true
    })

    const unsub = transport.subscribe(channel, "MailEntry", (payload) => reloaded.push(payload))

    win.__spinel.reads = {
      tables: ["mail_entries"],
      models: ["MailEntry"],
      partitions: { MailEntry: { mailbox_id: ["support"] } },
    }

    // 1. Unaffected table -> skipped (no patch, no reload)
    win.dispatchEvent(new CustomEvent("instant-record:records-changed", {
      detail: {
        changes: [{ type: "Issue", id: "i-1", op: "create", changed_columns: ["title"], attrs: { id: "i-1", title: "Other" } }],
      },
    }))
    assert.equal(reloaded.length, 0)
    assert.equal(skipped.length, 1)

    // 2. Unaffected partition -> skipped (no patch, no reload)
    win.dispatchEvent(new CustomEvent("instant-record:records-changed", {
      detail: {
        changes: [{ type: "MailEntry", id: "m-9", op: "create", changed_columns: ["id", "subject", "mailbox_id"], attrs: { id: "m-9", subject: "Billing", mailbox_id: "billing" } }],
      },
    }))
    assert.equal(reloaded.length, 0)
    assert.equal(skipped.length, 2)

    // 3. Matching partition with complete attrs -> patched surgically, ZERO reloads!
    win.dispatchEvent(new CustomEvent("instant-record:records-changed", {
      detail: {
        changes: [{ type: "MailEntry", id: "m-1", op: "update", changed_columns: ["subject"], attrs: { id: "m-1", mailbox_id: "support", subject: "After" } }],
      },
    }))
    assert.equal(prop.rows[0].subject, "After")
    assert.equal(reloaded.length, 0)

    // 4. Matching partition with omitted oversized column -> patcher declines -> falls back to reload!
    win.dispatchEvent(new CustomEvent("instant-record:records-changed", {
      detail: {
        changes: [{ type: "MailEntry", id: "m-1", op: "update", changed_columns: ["body"], attrs: { id: "m-1", mailbox_id: "support" } }],
      },
    }))
    assert.equal(reloaded.length, 1)
    assert.equal(reloaded[0].changes[0].id, "m-1")

    // 5. Wildcard -> falls back to reload with changes: null
    win.dispatchEvent(new CustomEvent("instant-record:records-changed", {
      detail: { changes: null },
    }))
    assert.equal(reloaded.length, 2)
    assert.equal(reloaded[1].changes, null)

    unpatch()
    unsub()
  })
})

const mail = (attrs, more = {}) => ({ type: "MailEntry", table: "mail_entries", id: "1", op: "update", changed_columns: ["subject"], attrs, ...more })

test("filterChanges and affectsReads find a delta by its model, else by its table", () => {
  const delta = mail({ subject: "x" })
  for (const [reads, expected] of [
    [{ models: ["MailEntry"] }, true],
    [{ tables: ["mail_entries"] }, true],
    [{ models: ["Issue"], tables: ["mail_entries"] }, true],
    [{ models: ["Issue"], tables: ["issues"] }, false],
    [{ models: [], tables: [] }, false],
    [{ models: "MailEntry", tables: null }, false],
    [{}, false],
  ]) {
    assert.equal(affectsReads([delta], reads), expected, JSON.stringify(reads))
    assert.deepEqual(filterChanges([delta], { model: "MailEntry", reads }), expected ? [delta] : [], JSON.stringify(reads))
  }
  // A delta without a type or a table is found by neither.
  assert.equal(affectsReads([{ id: "1", op: "update" }], { models: [""], tables: [""] }), false)
  assert.equal(affectsReads([{ ...delta, type: "" }], { models: [""], tables: ["mail_entries"] }), true)
  // A subscription may name the table.
  assert.deepEqual(filterChanges([delta], { model: "mail_entries" }), [delta])
})

test("filterChanges and affectsReads take a partition by either name", () => {
  const delta = mail({ mailbox_id: "support" })
  const theirs = { mailbox_id: ["billing"] }
  const ours = { mailbox_id: "support" }
  for (const [reads, affected, filtered] of [
    [{ models: ["MailEntry"], partitions: { mail_entries: theirs } }, false, false],
    [{ models: ["MailEntry"], partitions: { MailEntry: ours, mail_entries: theirs } }, true, true],
    [{ tables: ["mail_entries"], partitions: { mail_entries: theirs } }, false, false],
    // Read by table, the model's partition binds filterChanges alone.
    [{ tables: ["mail_entries"], partitions: { MailEntry: theirs } }, true, false],
    [{ models: ["MailEntry"], partitions: "none" }, true, true],
  ]) {
    assert.equal(affectsReads([delta], reads), affected, JSON.stringify(reads))
    assert.equal(filterChanges([delta], { model: "MailEntry", reads }).length === 1, filtered, JSON.stringify(reads))
  }
  assert.deepEqual(filterChanges([delta], { model: "MailEntry", partitions: theirs }), [])
})

test("a partition holds only over a value the delta carries and did not move", () => {
  const partitions = { mailbox_id: [1, 2] }
  const kept = (delta) => filterChanges([delta], { model: "MailEntry", partitions }).length === 1
  assert.equal(kept(mail({ mailbox_id: "2" })), true)
  assert.equal(kept(mail({ mailbox_id: 3 })), false)
  assert.equal(kept(mail({ mailbox_id: null })), true)
  assert.equal(kept(mail({})), true)
  assert.equal(kept(mail(Object.create({ mailbox_id: 3 }))), true)
  assert.equal(kept(mail(null)), true)
  assert.equal(kept(mail({ mailbox_id: 3 }, { changed_columns: ["mailbox_id"] })), true)
  assert.equal(kept(mail({ mailbox_id: 3 }, { changed_columns: ["mailbox_id"], op: "create" })), false)
  assert.equal(kept(mail({ mailbox_id: 3 }, { changed_columns: "mailbox_id" })), false)
})

test("a malformed delta affects what was read, and is no subscription's", () => {
  for (const delta of [null, undefined, "x"]) {
    assert.equal(affectsReads([delta], { models: ["MailEntry"] }), true)
    assert.equal(affectsReads([delta], { models: [], tables: [] }), false)
    assert.deepEqual(filterChanges([delta], { model: "MailEntry" }), [])
  }
  assert.equal(affectsReads([], { models: ["MailEntry"] }), false)
  assert.deepEqual(filterChanges("x", { model: "MailEntry" }), [])
})

test("applyRowDeltas says why it refuses, what is disallowed before what is missing", () => {
  const rows = [{ id: "1", title: "One" }]
  const short = { id: "1", changed_columns: ["title"], attrs: {} }
  const whole = { id: "1", changed_columns: ["title"], attrs: { title: "Two" } }
  const refused = (delta, options) => {
    const result = applyRowDeltas(rows, [delta], options)
    assert.equal(result.patched, false)
    assert.deepEqual(rows, [{ id: "1", title: "One" }])
    return result.reason
  }
  for (const op of ["create", "update"]) {
    const disallow = { [op === "create" ? "allowCreate" : "allowUpdate"]: false }
    assert.equal(refused({ ...short, op }, disallow), `${op}_disallowed`)
    assert.equal(refused({ ...short, op }), "incomplete_attrs")
    assert.equal(refused({ ...short, op, attrs: null }), "incomplete_attrs")
    assert.equal(refused({ ...short, op, attrs: Object.create({ title: "Two" }) }), "incomplete_attrs")
    // Asked before the caller's own say.
    assert.equal(refused({ ...short, op }, { matches: () => assert.fail("matches was asked") }), "incomplete_attrs")
  }
  assert.equal(refused({ ...short, op: "update", id: "9" }, { missingUpdate: "reload" }), "incomplete_attrs")
  assert.equal(refused({ ...whole, op: "update", id: "9" }, { missingUpdate: "reload" }), "missing_row")
  assert.equal(refused({ ...whole, op: "update" }, { update: () => null }), "cannot_update_row")
  assert.equal(refused({ ...whole, op: "create" }, { create: () => null }), "cannot_build_row")
  assert.equal(refused({ id: "2", op: "create" }), "cannot_build_row")
  assert.equal(refused({ ...short, op: "destroy" }, { allowDestroy: false }), "destroy_disallowed")
  assert.equal(refused({ ...short, op: "merge" }), "unknown_op")
  // Columns are read by a create or an update alone, and only once it is allowed.
  const unreadable = { ...short, changed_columns: [{ toString: 1, valueOf: 1 }] }
  assert.equal(refused({ ...unreadable, op: "merge" }), "unknown_op")
  assert.equal(refused({ ...unreadable, op: "create" }, { allowCreate: false }), "create_disallowed")
  assert.equal(refused({ ...unreadable, op: "update" }, { allowUpdate: false }), "update_disallowed")
  assert.deepEqual(applyRowDeltas(rows, [{ ...unreadable, op: "destroy" }]).rows, [])
  for (const delta of [null, "x", { id: "1" }]) assert.equal(refused(delta), "untyped_delta")
  assert.deepEqual(applyRowDeltas(null, []), { patched: false, reason: "rows_not_array" })
  assert.deepEqual(applyRowDeltas(rows, null), { patched: false, reason: "wildcard" })
})

test("applyRowDeltas puts, changes and drops rows as its options say", () => {
  const rows = [{ id: "1", title: "One" }, { id: "2", title: "Two" }]
  const apply = (delta, options) => applyRowDeltas(rows, [delta], options)
  const ids = (result) => result.rows.map((row) => row.id)
  const create = { op: "create", id: "3", changed_columns: ["title"], attrs: { title: "Three" } }
  const update = { op: "update", id: "1", changed_columns: ["title"], attrs: { title: "New" } }

  assert.deepEqual(ids(apply(create)), ["3", "1", "2"])
  assert.deepEqual(ids(apply(create, { insertAt: "end" })), ["1", "2", "3"])
  assert.deepEqual(ids(apply(create, { insertAt: (list, row) => [list[0], row, list[1]] })), ["1", "3", "2"])
  assert.deepEqual(apply({ ...create, id: 2 }).rows, [rows[0], { id: "2", title: "Three" }])
  assert.deepEqual(apply(create, { create: () => ({ id: "c" }) }).rows[0], { id: "c" })
  assert.deepEqual(apply({ ...create, changed_columns: null }).rows[0], { id: "3", title: "Three" })
  assert.deepEqual(apply(update, { update: (row, delta) => ({ ...row, was: row.title, title: delta.attrs.title }) }).rows[0], { id: "1", title: "New", was: "One" })
  assert.deepEqual(ids(apply(update, { matches: (row) => row.title !== "New" })), ["2"])

  // Nothing to change hands the rows back as they came.
  for (const [delta, options] of [
    [create, { matches: () => false }],
    [{ ...update, id: "9" }, {}],
    [{ op: "destroy", id: "9", changed_columns: ["title"] }, {}],
  ]) {
    const result = apply(delta, options)
    assert.equal(result.changed, false)
    assert.equal(result.rows, rows)
  }
  assert.deepEqual(ids(apply({ op: "destroy", id: "1", changed_columns: ["title"] })), ["2"])
})
