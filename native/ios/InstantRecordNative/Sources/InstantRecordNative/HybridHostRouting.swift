import Combine
import Foundation

/// One SwiftUI view tab of a hybrid app, holding the places pushed or
/// presented over it.
@MainActor
final class ViewTab: ObservableObject {
    let name: String
    @Published var path: [Route] = []
    @Published var sheet: Route?

    init(name: String) {
        self.name = name
    }
}

extension HybridHost {
    /// Open the place a widget's tap names (DeepLink): in a matching SwiftUI
    /// view tab, in the tab Ruby draws for a Ruby screen, over the page on
    /// show, or over a SwiftUI view tab when there is no page tab. False, and
    /// nothing happens, for a URL that names no place links may open.
    @discardableResult
    public func open(_ url: URL) -> Bool {
        guard let widgets else { return false }
        // What links may open, of what the app can draw.
        let drawn = app.map { screens.union([$0.home]) } ?? []
        guard let route = DeepLink.route(url, scheme: widgets.scheme, opens: widgets.opens.union(app.map { [$0.home] } ?? []), views: views, server: site.server),
              !route.isScreen || drawn.contains(route.screen) else { return false }
        // Nothing stays over what is opened.
        app?.sheet = nil
        for tab in shown.compactMap(\.page) where tab.sheet != nil {
            tab.sheet = nil
            app?.visited(tab.path, in: ObjectIdentifier(tab))
        }
        for tab in shown.compactMap(\.view) where tab.sheet != nil {
            tab.sheet = nil
            app?.visited(tab.path, in: ObjectIdentifier(tab))
        }
        func push(_ route: Route, onto path: inout [Route], in stack: ObjectIdentifier) {
            guard path.last != route else { return }
            app?.comesByLink(route)
            path.append(route)
            // The tab may not have been on show, and have no view to say so.
            app?.visited(path, in: stack)
        }
        let ruby = shown.first { if case .screen = $0.kind { true } else { false } }
        let page = shown.first { $0.id == selected && $0.page != nil } ?? shown.first { $0.page != nil }
        let view = shown.first { $0.id == selected && $0.view != nil } ?? shown.first { $0.view != nil }
        if let name = route.viewName,
           let matched = shown.first(where: { $0.id == selected && $0.view?.name == name }) ?? shown.first(where: { $0.view?.name == name }),
           let tab = matched.view {
            selected = matched.id
            if route.params.isEmpty {
                if !tab.path.isEmpty {
                    tab.path = []
                    app?.visited([], in: ObjectIdentifier(tab))
                }
            } else {
                push(route, onto: &tab.path, in: ObjectIdentifier(tab))
            }
        } else if let app, let ruby, route.isScreen || (page == nil && view == nil) {
            selected = ruby.id
            app.go(to: route)
        } else if let page, let tab = page.page {
            selected = page.id
            push(route, onto: &tab.path, in: ObjectIdentifier(tab))
        } else if let view, let tab = view.view {
            selected = view.id
            push(route, onto: &tab.path, in: ObjectIdentifier(tab))
        } else {
            return false
        }
        return true
    }
}
