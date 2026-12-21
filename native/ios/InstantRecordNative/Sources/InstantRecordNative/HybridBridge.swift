import Foundation

/// The script every page of a hybrid app runs. It reads the page's
/// `data-native` elements (InstantRecord::NativeHelper), says what they ask
/// for whenever that changes, and is the page's `window.InstantRecord`.
enum HybridBridge {
    static let caller = "instantRecordCall"
    static let handler = "instantRecordHybrid"

    static let script = #"""
    (() => {
      if (window.instantRecordHybrid) return
      const post = message => window.webkit?.messageHandlers?.instantRecordHybrid?.postMessage(message)
      const isObject = value => !!value && typeof value === "object" && !Array.isArray(value)
      const parseURL = value => {
        if (typeof value !== "string" || !value.trim()) return null
        try { return new URL(value, location.href) } catch { return null }
      }
      const allowedScheme = url => url.protocol === "http:" || url.protocol === "https:" || url.protocol === "instant-record:" || url.protocol === "mailto:" || url.protocol === "tel:" || url.protocol === "sms:" || url.protocol === "facetime:"
      const compile = pattern => {
        if (typeof pattern !== "string" || !pattern) return null
        try { return new RegExp(pattern) } catch { return null }
      }

      // What the page's elements say, put together. A toast is said once: its
      // element goes as it is read, so a page back from the cache is silent.
      const said = () => {
        const all = { badges: {} }
        document.querySelectorAll("[data-native]").forEach(el => {
          let part
          try { part = JSON.parse(el.getAttribute("data-native")) } catch { return }
          if (!isObject(part)) return
          if (part.toast) el.remove()
          const badges = isObject(part.badges) ? { ...all.badges, ...part.badges } : all.badges
          Object.assign(all, part, { badges })
        })
        if (isObject(all.navbar) && !all.navbar.title && !(Array.isArray(all.navbar.buttons) && all.navbar.buttons.some(button => button?.inTitle))) {
          all.navbar = { ...all.navbar, title: document.title }
        }
        return all
      }

      // By its parts: the origin of a scheme of one's own reads as "null".
      const same = url => url.protocol === location.protocol && url.host === location.host
      let places = []
      const opensNative = url => same(url) && places.find(place => place.pattern.test(url.pathname))?.page === false

      // Pages are drawn on the device or by the server. A link from one kind to
      // the other is the app's to follow.
      let here = []
      const local = location.protocol === "instant-record:"
      const crosses = url => same(url) && here.length > 0 && here.some(page => page.test(url.pathname)) !== local

      let canGoBack = false
      const mark = () => {
        // Only a real change is written: a write is a mutation, and the
        // observer would answer it with another, for ever.
        const root = document.documentElement
        if (root && !root.hasAttribute("data-native-app")) root.setAttribute("data-native-app", "")
        const body = document.body
        if (body && body.classList.contains("can-go-back") !== canGoBack) body.classList.toggle("can-go-back", canGoBack)
      }

      let last = ""
      const gather = () => {
        mark()
        const { tabs, form, navbar, fab, badges, toast } = said()
        // A release has drawn its page: its WebAssembly ran, and answered.
        const app = window.__spinel
        const drawn = !!app?.marks?.firstResponse && (app.marks.firstStatus ?? 200) < 500 && !app.lastFault
        const signals = { url: location.href, drawn, tabs: !!tabs, form: !!form, navbar: navbar || null, fab: fab || null, badges, toast: toast || null }
        const text = JSON.stringify(signals)
        if (text === last) return
        last = signals.toast ? "" : text
        post({ type: "signals", signals: text })
      }

      let waiting = false
      const soon = () => {
        if (waiting || document.readyState === "loading") return
        waiting = true
        queueMicrotask(() => { waiting = false; gather() })
      }

      window.instantRecordHybrid = {
        gather() { last = ""; gather() },
        routes(patterns, drawn) {
          places = Array.isArray(patterns) ? patterns.flatMap(place => {
            if (!isObject(place)) return []
            const pattern = compile(place.pattern)
            return pattern ? [{ ...place, pattern }] : []
          }) : []
          here = Array.isArray(drawn) ? drawn.map(compile).filter(Boolean) : []
        },
        back(can) { canGoBack = can; mark() },
        click(selector) {
          if (typeof selector !== "string" || !selector) return
          try { document.querySelector(selector)?.click() } catch {}
        },
        visit(url, replace) {
          if (window.Turbo?.visit) window.Turbo.visit(url, { action: replace ? "replace" : "advance" })
          else if (replace) location.replace(url)
          else location.assign(url)
        }
      }

      window.InstantRecord = Object.freeze({
        back() { post({ type: "back" }) },
        visit(url, options) { post({ type: "visit", url: String(url), replace: options?.replace === true }) },
        share(url) { post({ type: "share", url: String(url || location.href) }) },
        call: (name, args = {}) => window.webkit?.messageHandlers?.instantRecordCall?.postMessage({ name, arguments: args })
      })

      document.addEventListener("click", event => {
        const el = event.target?.closest?.("[data-native-haptic]")
        if (el) post({ type: "haptic", feedback: el.getAttribute("data-native-haptic") || "success" })
      }, true)

      // Ahead of Turbo and Inertia, which would otherwise fetch the page.
      window.addEventListener("click", event => {
        const link = event.target?.closest?.("a[href]")
        if (!link || event.defaultPrevented || event.button > 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || link.dataset.turboMethod || link.dataset.method || link.hasAttribute("download")) return
        if (link.getAttribute("href")?.startsWith("#")) return
        const url = parseURL(link.href)
        if (!url || !(opensNative(url) || crosses(url))) return
        event.preventDefault()
        event.stopImmediatePropagation()
        post({ type: "visit", url: url.href })
      }, true)

      document.addEventListener("turbo:before-visit", event => {
        const url = parseURL(event.detail?.url)
        if (!url || !(opensNative(url) || crosses(url))) return
        event.preventDefault()
        post({ type: "visit", url: url.href })
      })
      document.addEventListener("turbo:before-fetch-response", event => {
        const to = event.detail?.fetchResponse?.header?.("X-Instant-Record-Location")
        const url = parseURL(to)
        if (!url) return
        event.preventDefault()
        if (!allowedScheme(url)) return
        if (same(url) && !opensNative(url) && !crosses(url)) {
          if (window.Turbo?.visit) window.Turbo.visit(url.href)
          else location.assign(url.href)
        } else {
          post({ type: "visit", url: url.href })
        }
      })

      mark()
      document.addEventListener("DOMContentLoaded", gather)
      window.addEventListener("pageshow", event => { if (event.persisted) window.instantRecordHybrid.gather() })
      new MutationObserver(soon).observe(document, { subtree: true, childList: true, attributes: true, characterData: true })
    })()
    """#
}
