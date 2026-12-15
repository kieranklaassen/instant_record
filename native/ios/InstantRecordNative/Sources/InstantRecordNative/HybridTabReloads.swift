import Foundation
import WebKit

extension HybridTab {
    private static let selectDirtyScript = """
    const selectDirty = field => {
      const options = [...field.options]
      if (field.multiple) return options.some(option => option.selected !== option.defaultSelected)
      const fallback = field.size > 1 ? null : (options.find(option => !option.disabled && !option.closest("optgroup")?.disabled) ?? null)
      const initial = options.findLast(option => option.defaultSelected) ?? fallback
      const current = field.selectedIndex >= 0 ? options[field.selectedIndex] : null
      return current !== initial
    }
    """

    /// The app's data changed: a page drawn from it is drawn again in place.
    func recordsChanged() {
        // A release redraws its own pages, from its own database.
        guard web.url?.scheme == LocalPages.scheme, site.local?.release == nil else {
            if site.local?.shares == true, web.url?.scheme == LocalPages.scheme { run("window.__spinel?.changed?.()") }
            return
        }
        // Not under a form that is being filled in or sent: it would be lost.
        run("""
        \(Self.selectDirtyScript)
        const event = new CustomEvent("instant-record:records-changed", { cancelable: true })
        const fields = [...document.querySelectorAll("input, textarea, select")].filter(field => field.type !== "hidden")
        const filled = fields.some(field => field.type === "checkbox" || field.type === "radio" ? field.checked !== field.defaultChecked :
          field.options ? selectDirty(field) : field.value !== field.defaultValue)
        const busy = document.querySelector("[aria-busy=true]") || document.activeElement?.matches?.("input, textarea, select, [contenteditable]") || form
        if (window.dispatchEvent(event) && !busy && !filled) window.Turbo?.session?.refresh?.(location.href)
        """, ["form": signals?.form ?? false])
    }

    #if DEBUG
    /// The Ruby that draws this page was saved. A page that cannot be drawn
    /// now is left as it is, with what is typed, which is put back in one
    /// that can.
    func redrawn() {
        redrawnSlot.cancel()
        guard hasCommittedScheme(LocalPages.scheme), failure == nil, let url = web.url, let local = site.local, local.release == nil else { return }
        let generation = navigationGeneration
        tellRoutes()
        let slot = redrawnSlot
        let token = UUID()
        let task = Task { [weak self] in
            defer { slot.clear(matching: token) }
            guard !Task.isCancelled else { return }
            let answer = await local.answer(URLRequest(url: url))
            guard !Task.isCancelled, answer.status < 500,
                  let self, self.isCommitted, self.navigationGeneration == generation, self.web.url == url else { return }
            slot.clear(matching: token)
            self.run("""
            \(Self.selectDirtyScript)
            const at = location.href
            const fields = () => [...document.querySelectorAll("input, textarea, select")].filter(field => !["hidden", "file", "password"].includes(field.type))
            const name = (field, n) => field.id ? "#" + field.id : (field.name || "") + ":" + n
            const chosen = field => field.options ? [...field.options].filter(option => option.selected).map(option => option.value) : null
            const said = fields().map((field, n) => ({ name: name(field, n), value: field.value, checked: field.checked, chosen: chosen(field),
              changed: field.type === "checkbox" || field.type === "radio" ? field.checked !== field.defaultChecked :
                field.options ? selectDirty(field) : field.value !== field.defaultValue })).filter(field => field.changed)
            const inside = fields().indexOf(document.activeElement)
            const focused = inside < 0 ? null : name(document.activeElement, inside)
            const back = () => {
              if (location.href !== at) return
              fields().forEach((field, n) => {
                const was = said.find(one => one.name === name(field, n))
                if (was) {
                  if (field.options) [...field.options].forEach(option => { option.selected = was.chosen.includes(option.value) })
                  else field.value = was.value
                  field.checked = was.checked
                }
                if (focused === name(field, n)) field.focus({ preventScroll: true })
              })
            }
            if (window.Turbo?.visit) {
              addEventListener("turbo:load", back, { once: true })
              setTimeout(() => removeEventListener("turbo:load", back), 3000)
              window.Turbo.visit(at, { action: "replace" })
            } else if (!said.length && !focused) location.reload()
            """)
        }
        slot.replace(with: task, token: token)?.cancel()
    }
    #endif

    /// The database under a page that shares it is another file.
    func databaseReplaced() {
        guard site.local?.shares == true else { return }
        reloadLocal()
    }

    /// What is on show is another account's.
    func accountChanged() {
        path = []
        sheet = nil
        pendingReplace = nil
        site.activeApp?.visited([], in: ObjectIdentifier(self))
        signals = nil
        toast = nil
        sharing = nil
        canGoBack = false
        forms.removeAllObjects()
        reloadForAccountChange()
    }

    private func reloadLocal() {
        let hadPending = pendingNavigation != nil
        if hasCommittedScheme(LocalPages.scheme), failure == nil {
            let current = web.url
            beginNavigation()
            if let navigation = web.reload() {
                committedURL = nil
                provisionalNavigation = navigation
                if let current { asked = current }
                return
            }
        }
        let localTarget = asked?.scheme == LocalPages.scheme ? asked : (web.url?.scheme == LocalPages.scheme ? web.url : nil)
        let pendingStart = !isCommitted && started && site.local != nil && (hadPending || asked == nil)
        guard localTarget != nil || pendingStart else { return }
        beginNavigation(stopLoading: true)
        failure = nil
        if let localTarget {
            committedURL = nil
            asked = localTarget
            provisionalNavigation = web.load(URLRequest(url: localTarget))
        } else {
            go(start)
        }
    }

    private func reloadForAccountChange() {
        let hadPending = pendingNavigation != nil
        if isCommitted, failure == nil, let current = web.url, site.owns(current) {
            beginNavigation()
            committedURL = nil
            asked = current
            if let navigation = web.reload() {
                provisionalNavigation = navigation
            } else {
                provisionalNavigation = web.load(URLRequest(url: current))
            }
            return
        }
        let target: URL? = if let asked, site.owns(asked) {
            asked
        } else if let current = web.url, site.owns(current) {
            current
        } else {
            nil
        }
        let pendingStart = !isCommitted && started && (hadPending || asked == nil)
        beginNavigation(stopLoading: true)
        committedURL = nil
        provisionalNavigation = nil
        failure = nil
        if let target {
            asked = target
            provisionalNavigation = web.load(URLRequest(url: target))
        } else if pendingStart {
            go(start)
        }
    }
}
