import SwiftUI
import WebKit

/// Which of iOS's bars show. The Mac has a toolbar and its own tabs.
struct Bars: ViewModifier {
    var tabs: Bool?
    var navigation: Bool?

    func body(content: Content) -> some View {
        #if os(iOS)
        if let tabs {
            content.toolbar(tabs ? .visible : .hidden, for: .tabBar)
        } else {
            content.navigationBarTitleDisplayMode(.inline).toolbar(navigation == false ? .hidden : .visible, for: .navigationBar)
        }
        #else
        content
        #endif
    }
}

/// Tabs that become a sidebar where there is room for one, on iPad.
struct Roomy: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) { content.tabViewStyle(.sidebarAdaptable) } else { content }
    }
}

extension ToolbarItemPlacement {
    #if os(iOS)
    static var start: ToolbarItemPlacement { .topBarLeading }
    #else
    static var start: ToolbarItemPlacement { .navigation }
    #endif
}

#if os(macOS)
struct WebPage: NSViewRepresentable {
    let page: HybridTab
    let pulls: Bool
    func makeNSView(context: Context) -> WKWebView { page.web }
    func updateNSView(_ web: WKWebView, context: Context) {}
}

struct ShareSheet: View {
    let url: URL
    var body: some View { ShareLink(item: url).padding(40) }
}
#else
/// The web view itself, with a pull that reloads it.
struct WebPage: UIViewRepresentable {
    let page: HybridTab
    let pulls: Bool

    func makeUIView(context: Context) -> WKWebView { page.web }

    func updateUIView(_ web: WKWebView, context: Context) {
        if !pulls {
            web.scrollView.refreshControl = nil
        } else if web.scrollView.refreshControl == nil {
            let control = UIRefreshControl()
            control.addAction(UIAction { [weak page] _ in page?.reload() }, for: .valueChanged)
            web.scrollView.refreshControl = control
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
