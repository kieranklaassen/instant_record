// How a record's last write stands (InstantRecord::WriteStatus), for the worker
// and the page.

const ACTIONS = ["write_amend", "write_retry", "write_let_go"];

export const isWriteRead = (action) => action === "write_statuses";
export const isWriteAction = (action) => ACTIONS.includes(action);

// A form's address below sync_notices: "writes/amend".
export function writeRoute(parts, verb) {
  if (verb !== "POST" || parts.length !== 2 || parts[0] !== "writes") return null;
  const action = `write_${parts[1]}`;
  return isWriteAction(action) ? action : null;
}

const escaped = (text) => String(text ?? "").replace(/[&<>"']/g, (char) => `&#${char.charCodeAt(0)};`);

// A browser reads a backslash in an address as a slash.
export function localPath(path) {
  return typeof path === "string" && path.startsWith("/") && !path.startsWith("//") && !path.includes("\\") ? path : "/";
}

// What a form shows when its write could not be changed, as when the model's
// own rules refuse the new text.
export function failurePage(error, returnTo) {
  const back = localPath(returnTo);
  return `<!doctype html><title>Not changed</title><p role="alert" data-write-failure>${escaped(error || "The write could not be changed.")}</p><p><a href="${escaped(back)}">Back</a></p>`;
}

export function showFailure(form, html, parser = new DOMParser()) {
  const said = parser.parseFromString(html, "text/html").querySelector("[data-write-failure]")?.textContent;
  let alert = form.querySelector("[data-write-failure]");
  if (!alert) {
    alert = form.ownerDocument.createElement("p");
    alert.setAttribute("role", "alert");
    alert.setAttribute("data-write-failure", "");
    form.prepend(alert);
  }
  alert.textContent = said || "The write could not be changed.";
}

// A write that is being amended.
export const OPEN_FORM_HOLDER = ".ir-write-status";
export const OPEN_FORM = "details.ir-write-status__amend[open]";

const UNSETTLED = '[data-write-state="waiting"], [data-write-state="held"]';
const MAX_TIMEOUT_MS = 2_147_483_647;

// An accepted write changes no record, so nothing announces it. A page that
// shows one waiting, or held, is drawn again once a sync pass has answered, and
// when the hold ends. `redraw` draws it.
export function watchWriteStates({ page = document, redraw, now = Date.now, later = setTimeout } = {}) {
  let due = null;
  let put = false;

  // Not from under a person who is amending: then when they are done.
  const draw = () => {
    put = !!page.querySelector(OPEN_FORM);
    if (!put) redraw();
  };

  const unsettled = () => [...page.querySelectorAll(UNSETTLED)];

  const holds = () => {
    const releases = unsettled()
      .map((element) => (element.dataset.writeState === "held" ? Date.parse(element.dataset.writeReleaseAt || "") : NaN))
      .filter((at) => !Number.isNaN(at));
    if (!releases.length) return;
    const at = Math.min(...releases);
    if (due === at) return;
    due = at;
    later(() => {
      if (due !== at) return;
      due = null;
      if (unsettled().length) draw();
    }, Math.min(Math.max(at - now(), 0) + 50, MAX_TIMEOUT_MS));
  };

  return {
    // A page was drawn.
    drawn: holds,
    // Ruby told of something.
    heard(name) {
      if ((name === "drain.instant_record" || name === "poison_pill.instant_record") && unsettled().length) draw();
    },
    // A form of the page was opened or closed.
    toggled() {
      if (put) draw();
    },
  };
}
