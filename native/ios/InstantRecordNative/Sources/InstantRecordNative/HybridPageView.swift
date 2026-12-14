import SwiftUI
import WebKit

/// A page that a native stack, a sheet or a Ruby screen holds. What it opens
/// goes where its holder's links go.
struct PagePlace: View {
    @StateObject private var page: HybridTab
    private let pushed: Bool
    @Environment(\.opens) private var opens
    @Environment(\.embedded) private var embedded

    init(site: HybridSite, path: String, pushed: Bool = true) {
        _page = StateObject(wrappedValue: {
            let tab = HybridTab(site: site, path: path)
            tab.forwardsReplace = true
            return tab
        }())
        self.pushed = pushed
    }

    init(page: @autoclosure @escaping () -> HybridTab, pushed: Bool = true) {
        _page = StateObject(wrappedValue: {
            let tab = page()
            tab.forwardsReplace = true
            return tab
        }())
        self.pushed = pushed
    }

    var body: some View {
        content
            .onAppear {
                consumePendingReplace()
            }
            .onChange(of: page.pendingReplace) { _, _ in
                consumePendingReplace()
            }
            .onChange(of: page.path) { _, now in
                guard !now.isEmpty else { return }
                page.path = []
                for route in now { opens.push?(route) }
            }
            .onChange(of: page.sheet) { _, now in
                if let route = now { page.sheet = nil; opens.sheet?(route) }
            }
    }

    private func consumePendingReplace() {
        guard let next = page.pendingReplace else { return }
        page.pendingReplace = nil
        if let replace = opens.replace, opens.canReplace?() ?? true {
            replace(next.route)
        } else {
            opens.push?(next.route)
        }
    }

    @ViewBuilder private var content: some View {
        if embedded {
            HybridPage(page: page, bar: .none)
        } else if pushed {
            HybridPage(page: page, bar: .always)
        } else {
            NavigationStack { HybridPage(page: page, bar: .always) }
        }
    }
}

/// One page under its native bar.
struct HybridPage: View {
    enum Bar { case asked, always, none }
    @ObservedObject var page: HybridTab
    /// `asked`: a bar when the page asks for one. `always`: also without,
    /// for the way back. `none`: the holder's.
    var bar = Bar.asked
    @Environment(\.theme) private var theme

    private var navbar: PageSignals.Navbar? { page.failure == nil ? page.signals?.navbar : nil }

    var body: some View {
        Group {
            if bar == .none {
                content
            } else {
                content
                    .navigationTitle(navbar?.title ?? page.web.title ?? "")
                    .navigationBarBackButtonHidden(page.canGoBack)
                    .toolbar { if let navbar { items(navbar) } else if bar == .always { back } }
                    .modifier(Bars(navigation: navbar != nil || bar == .always))
                    .modifier(TitleMenu(items: navbar?.buttons.first(where: \.inTitle)?.items ?? [], page: page))
            }
        }
        .overlay(alignment: .bottomTrailing) { fab }
        .overlay(alignment: .top) { toast }
        .sheet(isPresented: Binding(get: { page.sharing != nil }, set: { if !$0 { page.sharing = nil } })) {
            if let url = page.sharing { ShareSheet(url: url).presentationDetents([.medium, .large]) }
        }
        .onAppear { page.load() }
    }

    private var content: some View {
        ZStack {
            WebPage(page: page, pulls: bar != .none && page.signals?.navbar?.pullToRefresh ?? true)
                .ignoresSafeArea(edges: bar == .none ? [] : .all)
            if let failure = page.failure { failed(failure) }
        }
    }

    @ViewBuilder private var fab: some View {
        if page.failure == nil, let fab = page.signals?.fab {
            Button { page.tap(fab) } label: {
                Group {
                    if fab.title.isEmpty { Image(systemName: fab.icon) } else { Label(fab.title, systemImage: fab.icon) }
                }
                .font(.title3.weight(.semibold))
                .padding(16)
            }
            .foregroundStyle(.white)
            .background(fab.color.flatMap(HybridConfig.hex).map { Color(Theme.Shade(light: $0, dark: $0)) } ?? theme.tint, in: Capsule())
            .shadow(radius: 6, y: 2)
            .padding(16)
            .accessibilityIdentifier("hybrid-fab")
        }
    }

    @ToolbarContentBuilder private var back: some ToolbarContent {
        ToolbarItem(placement: .start) {
            if page.canGoBack { Button { page.back() } label: { Label("Back", systemImage: "chevron.backward") } }
        }
    }

    private func failed(_ why: String) -> some View {
        ContentUnavailableView {
            Label("This page could not be loaded", systemImage: "wifi.slash")
        } description: {
            Text(why)
        } actions: {
            Button("Retry") { page.retry() }.accessibilityIdentifier("hybrid-retry")
        }
        .background(.background)
    }

    @ViewBuilder private var toast: some View {
        if let toast = page.toast {
            Label(toast.message, systemImage: toast.icon ?? "checkmark.circle.fill")
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityIdentifier("hybrid-toast")
                .task(id: toast) {
                    AccessibilityNotification.Announcement(toast.message).post()
                    try? await Task.sleep(for: .seconds(3))
                    if !Task.isCancelled { withAnimation { page.dismissToast() } }
                }
        }
    }

    @ToolbarContentBuilder private func items(_ navbar: PageSignals.Navbar) -> some ToolbarContent {
        back
        ToolbarItemGroup(placement: .start) { buttons(navbar.buttons.filter(\.leading)) }
        if !navbar.segments.isEmpty {
            ToolbarItem(placement: .principal) {
                Picker(navbar.title, selection: segment(navbar.segments)) {
                    ForEach(Array(navbar.segments.enumerated()), id: \.offset) { Text($1.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            buttons(navbar.buttons.filter { !$0.leading && !$0.inTitle })
            if let submit = navbar.submit {
                Button(submit.title.isEmpty ? "Save" : submit.title) { page.tap(submit) }.fontWeight(.semibold)
            }
        }
    }

    private func segment(_ segments: [PageSignals.Item]) -> Binding<Int> {
        Binding(get: { segments.firstIndex(where: \.selected) ?? 0 }, set: {
            guard segments.indices.contains($0) else { return }
            page.tap(segments[$0], replace: true)
        })
    }

    private func buttons(_ items: [PageSignals.Item]) -> some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            if item.share {
                ShareLink(item: page.shared(item)) { ItemLabel(item: item) }
            } else if item.items.isEmpty {
                Button { page.tap(item) } label: { ItemLabel(item: item) }
                    .fontWeight(item.selected ? .bold : nil)
            } else {
                Menu { Choices(items: item.items, page: page) } label: { ItemLabel(item: item) }
            }
        }
    }

}

/// A menu's lines.
private struct Choices: View {
    let items: [PageSignals.Item]
    let page: HybridTab

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            if item.share {
                ShareLink(item: page.shared(item)) { ItemLabel(item: item) }
            } else if item.selected {
                Toggle(isOn: Binding(get: { true }, set: { _ in page.tap(item) })) { ItemLabel(item: item) }
            } else {
                Button(role: item.destructive ? .destructive : nil) { page.tap(item) } label: { ItemLabel(item: item) }
            }
        }
    }
}

private struct ItemLabel: View {
    let item: PageSignals.Item
    var body: some View {
        if item.icon.isEmpty { Text(item.title) } else { Label(item.title, systemImage: item.icon) }
    }
}

/// A menu on the bar's title, when the page puts one there.
private struct TitleMenu: ViewModifier {
    let items: [PageSignals.Item]
    let page: HybridTab

    func body(content: Content) -> some View {
        if items.isEmpty { content } else { content.toolbarTitleMenu { Choices(items: items, page: page) } }
    }
}
