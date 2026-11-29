import assert from "node:assert/strict"
import { test } from "node:test"
import { NO_WRITE, createWriteStatusesStore, tellsOfWrites } from "./write-statuses.js"

const status = (id, state, extra = {}) => ({ ...NO_WRITE, record_type: "Note", record_id: id, state, ...extra })
const after = (ms) => new Promise((done) => setTimeout(done, ms))

const setup = (answer) => {
  const asked = []
  const seen = []
  const store = createWriteStatusesStore({
    recordType: "Note",
    call: async (input) => {
      asked.push(input)
      return answer(input)
    },
    onChange: (state) => seen.push(state),
  })
  return { store, asked, seen }
}

test("a list is read with one call, and the same list again asks nothing", async () => {
  const { store, asked } = setup((input) => ({ ok: true, statuses: input.ids.map((id) => status(id, "waiting")) }))
  await store.watch(["a", "b", "a", null, 3])
  await store.watch(["a", "b", "3"])
  assert.deepEqual(asked, [{ action: "write_statuses", type: "Note", ids: ["a", "b", "3"] }])
  assert.equal(store.of(3).state, "waiting")
  assert.equal(store.of("other").state, "none")
})

test("records no longer watched are forgotten", async () => {
  const { store } = setup((input) => ({ ok: true, statuses: input.ids.map((id) => status(id, "settled")) }))
  await store.watch(["a", "b"])
  await store.watch(["b"])
  assert.deepEqual(Object.keys(store.snapshot().statuses), ["b"])
  await store.watch([])
  assert.deepEqual(store.snapshot().statuses, {})
})

test("amend, retry and letGo reach the bridge and take its answer", async () => {
  const { store, asked } = setup((input) => ({
    ok: true,
    statuses: input.ids ? input.ids.map((id) => status(id, "returned")) : [status(input.id, "waiting")],
  }))
  await store.watch(["a"])
  await store.amend("a", { title: "New" })
  assert.equal(store.of("a").state, "waiting")
  await store.retry("a")
  await store.letGo("a")
  assert.deepEqual(asked.slice(1).map((input) => [input.action, input.id, input.overrides]), [
    ["write_amend", "a", { title: "New" }],
    ["write_retry", "a", {}],
    ["write_let_go", "a", {}],
  ])
})

test("a failure keeps what is known and says why", async () => {
  let fail = false
  const { store } = setup((input) => {
    if (fail === "throw") throw new Error("worker gone")
    return fail ? { ok: false, error: "Title can't be blank" } : { ok: true, statuses: input.ids.map((id) => status(id, "returned")) }
  })
  await store.watch(["a"])
  fail = true
  assert.equal((await store.amend("a", { title: "" })).ok, false)
  assert.equal(store.snapshot().error, "Title can't be blank")
  assert.equal(store.of("a").state, "returned")
  fail = "throw"
  await store.refresh()
  assert.equal(store.snapshot().error, "worker gone")
  fail = false
  await store.refresh()
  assert.equal(store.snapshot().error, null)
})

test("a read answered after a later action does not undo it", async () => {
  let release
  const { store } = setup((input) => {
    if (input.action === "write_retry") return { ok: true, statuses: [status("a", "waiting")] }
    if (release === undefined) {
      release = null
      return { ok: true, statuses: [status("a", "returned")] }
    }
    return new Promise((done) => { release = () => done({ ok: true, statuses: [status("a", "returned")] }) })
  })
  await store.watch(["a"])
  const slow = store.refresh()
  await store.retry("a")
  release()
  await slow
  assert.equal(store.of("a").state, "waiting")
})

test("a watch begun, disposed of and begun again has its answer, as React does in development", async () => {
  const { store, asked } = setup(async (input) => {
    await after(5)
    return { ok: true, statuses: input.ids.map((id) => status(id, "waiting")) }
  })
  const first = store.watch(["a"])
  store.dispose()
  await store.watch(["a"])
  await first
  assert.equal(asked.length, 2)
  assert.equal(store.of("a").state, "waiting")
})

test("an action that fails while a list is read leaves the list read, and its reason", async () => {
  let done
  const { store, asked } = setup((input) => {
    if (input.action === "write_retry") return { ok: false, error: "Not now" }
    if (!done) return new Promise((resolve) => { done = () => resolve({ ok: true, statuses: [] }) })
    return { ok: true, statuses: input.ids.map((id) => status(id, "waiting")) }
  })
  const first = store.watch(["a", "b"])
  await store.retry("a")
  done()
  await first
  assert.equal(store.of("b").state, "waiting")
  assert.equal(store.snapshot().error, "Not now")
  assert.equal(asked.length, 3)
})

test("an action names the write that was shown", async () => {
  const { store, asked } = setup((input) => ({ ok: true, statuses: [status("a", "returned", { mutation_id: "m1" })] }))
  await store.watch(["a"])
  await store.letGo("a")
  await store.amend("a", { title: "x" }, "m0")
  assert.deepEqual(asked.slice(1).map((one) => one.mutation_id), ["m1", "m0"])
})

test("a hold that ends is read again", async () => {
  let state = "held"
  const { store, asked } = setup(() => ({ ok: true, statuses: [status("a", state, { release_at: new Date(Date.now() + 20).toISOString() })] }))
  await store.watch(["a"])
  state = "waiting"
  await after(150)
  assert.equal(asked.length, 2)
  assert.equal(store.of("a").state, "waiting")
  store.dispose()
})

test("a sync pass tells of writes, and other notifications do not", () => {
  assert.equal(tellsOfWrites("drain.instant_record"), true)
  assert.equal(tellsOfWrites("poll.instant_record"), false)
  assert.equal(tellsOfWrites(undefined), false)
})
