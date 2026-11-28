// InstantRecord for an Inertia page in React. It ships in the gem:
//
//   npm install "$(bundle show instant_record)/frontend"
//
//   import { instantRecord } from "instant_record"
//   createInertiaApp({ ...instantRecord(), resolve, setup })
//
// The page stays an ordinary Inertia page: props in, visits out. These make
// its live props follow the local database and, in the compiled runtime, let
// that database answer its visits.
//
// Beside those are the pieces a list page is built from, none of which knows
// what the rows are: LiveList and useLiveWindow (a virtual list that widens
// with the scroll), useKeyboardNavigation (a focused row), useShortcuts (one
// table of key bindings), useSelection (rows picked, with ranges),
// useUndoable (writes held so they can be taken back) and write (a form post
// that visits nothing).
//
// And fileStore with useFile: the bytes of records that declare `sync_file`,
// kept in this browser, sent to the server in the background and fetched from
// it when asked for. It needs neither Inertia nor a local database.
import { localHttpClient, write } from "./http.js"
import { affectsReads, applyRowDeltas, createLiveTransport, filterChanges, liveTransport, patchProp } from "./live.js"
import { local } from "./window.js"

// InstantRecord's Inertia pages place the first page in an attribute
// of the root element, where plain escaping is enough. Apps using
// inertia_rails's script element leave data-page absent and fall through.
const pageInAttribute = (id = "app") => {
  const page = document.getElementById(id)?.dataset.page
  return page ? { page: JSON.parse(page) } : {}
}

export const instantRecord = (options) => ({
  live: options ? createLiveTransport(options) : liveTransport,
  ...pageInAttribute(),
  ...(local() ? { http: localHttpClient } : {}),
})

export { affectsReads, applyRowDeltas, createLiveTransport, filterChanges, liveTransport, localHttpClient, patchProp, write }
export { local, useHistory, useLiveParam, useLiveSearch, useLiveWindow, useStableRows, widenWindow } from "./window.js"
export { resolveFocus } from "./focus.js"
export { useKeyboardNavigation } from "./keyboard.js"
export { chord, keycaps, match } from "./chord.js"
export { useShortcuts } from "./shortcuts.js"
export { rangeBetween } from "./range.js"
export { useSelection } from "./selection.js"
export { durableHeldActions, heldActions } from "./held.js"
export { useUndoable } from "./undo.js"
export { default as LiveList } from "./LiveList.js"
export { DEFAULT_CHUNK_SIZE, FileMissing, FileStore, NoRoom, fileStore } from "./files.js"
export { useFile } from "./file.js"
export { SYNC_NOTICES_EVENT, createSyncNoticesStore, diffNotice, useSyncNotices } from "./notices.js"
export { NO_WRITE, WriteStatus, createWriteStatusesStore, useWriteStatus, useWriteStatuses } from "./write-status.js"
