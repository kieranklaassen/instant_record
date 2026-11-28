import assert from "node:assert/strict";
import { test } from "node:test";
import { failurePage, isWriteAction, isWriteRead, watchWriteStates, writeRoute } from "./write-states.js";

const page = (...states) => ({
  querySelectorAll: () => states.filter((one) => ["waiting", "held"].includes(one.writeState)).map((dataset) => ({ dataset })),
});

test("a form's address names one of the three actions", () => {
  assert.equal(writeRoute(["writes", "amend"], "POST"), "write_amend");
  assert.equal(writeRoute(["writes", "let_go"], "POST"), "write_let_go");
  assert.equal(writeRoute(["writes", "amend"], "GET"), null);
  assert.equal(writeRoute(["writes", "statuses"], "POST"), null);
  assert.equal(writeRoute(["n-1", "retry"], "POST"), null);
  assert.equal(writeRoute(["writes", "amend", "x"], "POST"), null);
});

test("reading how writes stand is not an action", () => {
  assert.ok(isWriteRead("write_statuses"));
  assert.ok(!isWriteAction("write_statuses"));
  assert.ok(isWriteAction("write_retry"));
  assert.ok(!isWriteAction("retry"));
});

test("a page that shows a waiting write is drawn again after a sync pass, and another is not", () => {
  let drawn = 0;
  const redraw = () => { drawn++; };
  watchWriteStates({ page: page({ writeState: "waiting" }), redraw }).heard("drain.instant_record");
  assert.equal(drawn, 1);
  watchWriteStates({ page: page({ writeState: "waiting" }), redraw }).heard("poll.instant_record");
  watchWriteStates({ page: page({ writeState: "settled" }), redraw }).heard("drain.instant_record");
  watchWriteStates({ page: page(), redraw }).heard("drain.instant_record");
  assert.equal(drawn, 1);
});

test("a page that shows a held write is drawn again when the hold ends, once", () => {
  let drawn = 0;
  const waits = [];
  const watch = watchWriteStates({
    page: page({ writeState: "held", writeReleaseAt: "2026-11-28T10:00:05Z" }, { writeState: "held", writeReleaseAt: "2026-11-28T10:00:09Z" }),
    redraw: () => { drawn++; },
    now: () => Date.parse("2026-11-28T10:00:00Z"),
    later: (run, ms) => waits.push([run, ms]),
  });
  watch.drawn();
  watch.drawn();
  assert.deepEqual(waits.map(([, ms]) => ms), [5050]);
  waits[0][0]();
  assert.equal(drawn, 1);
});

test("what went wrong is shown as text, with a way back that stays here", () => {
  const html = failurePage("<b>Title</b> can't be blank", "//elsewhere.test");
  assert.ok(!html.includes("<b>"));
  assert.ok(html.includes('href="/"'));
  assert.ok(failurePage("x", '/notes?a="b"').includes('href="/notes?a=&#34;b&#34;"'));
});
