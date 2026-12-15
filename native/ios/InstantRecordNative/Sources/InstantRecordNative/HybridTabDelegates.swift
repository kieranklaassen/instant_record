import Foundation
import WebKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

extension HybridTab: WKNavigationDelegate, WKUIDelegate {
    private static func isUserInitiated(_ type: WKNavigationType) -> Bool {
        switch type {
        case .linkActivated, .formSubmitted, .formResubmitted:
            return true
        case .backForward, .reload, .other:
            return false
        @unknown default:
            return false
        }
    }

    private static func allowsLocalNavigation(_ url: URL, method: String, mainFrame: Bool, for action: WKNavigationAction) -> Bool {
        guard url.scheme == LocalPages.scheme else { return true }
        // A frame shows no page of the device, and only a page of its own sends one a form.
        let source = action.sourceFrame.securityOrigin
        let own = source.protocol == LocalPages.scheme && source.host == "app" && action.sourceFrame.isMainFrame
        return mainFrame && (method == "GET" || own)
    }

    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        // No target frame is a new window, which this app has none of.
        let mainFrame = action.targetFrame?.isMainFrame ?? true
        let userInitiated = Self.isUserInitiated(action.navigationType)
        if mainFrame, pendingNavigation != nil, !userInitiated {
            return decisionHandler(.cancel)
        }
        let method = (action.request.httpMethod ?? "GET").uppercased()
        switch decide(url, mainFrame: mainFrame, method: method) {
        case .stay:
            guard Self.allowsLocalNavigation(url, method: method, mainFrame: mainFrame, for: action) else {
                return decisionHandler(.cancel)
            }
            if action.targetFrame?.isMainFrame == true {
                if userInitiated { beginNavigation() }
                asked = url
            }
            decisionHandler(.allow)
        case .outside:
            site.outside(url)
            decisionHandler(.cancel)
        case .refuse: decisionHandler(.cancel)
        }
    }

    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // decidePolicyFor has sent an address of another server outside.
        guard let url = action.request.url else { return nil }
        let method = (action.request.httpMethod ?? "GET").uppercased()
        guard decide(url, method: method) == .stay,
              Self.allowsLocalNavigation(url, method: method, mainFrame: true, for: action) else { return nil }
        let userInitiated = Self.isUserInitiated(action.navigationType)
        guard pendingNavigation == nil || userInitiated else { return nil }
        if method == "GET", site.place(at: url) != nil {
            visit(url.absoluteString)
            return nil
        }
        if userInitiated { beginNavigation() }
        asked = url
        webView.load(action.request)
        return nil
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        provisionalNavigation = navigation
    }

    // Before the page's images have come: it is already there to be tapped.
    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let current = provisionalNavigation, current !== navigation { return }
        committedURL = webView.url
        provisionalNavigation = nil
        site.local?.committed(webView)
        moved()
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let current = provisionalNavigation, current !== navigation { return }
        if provisionalNavigation === navigation { provisionalNavigation = nil }
        failure = nil
        ended()
        moved()
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if let current = provisionalNavigation, current !== navigation { return }
        if provisionalNavigation === navigation { provisionalNavigation = nil }
        failed(error)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if let current = provisionalNavigation, current !== navigation { return }
        if provisionalNavigation === navigation { provisionalNavigation = nil }
        failed(error)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let currentURL = isCommitted && failure == nil ? webView.url : nil
        committedURL = nil
        provisionalNavigation = nil
        // It may have had the database on loan.
        site.local?.lender?.revoke(from: webView)
        if let currentURL { asked = currentURL }
        reload()
    }

    private func failed(_ error: Error) {
        ended()
        let error = error as NSError
        // Not failures: a load another took the place of, and one that became
        // something else (the policy said no).
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain", error.code == 102 { return }
        failure = error.localizedDescription
    }

    private func ended() {
        #if os(iOS)
        web.scrollView.refreshControl?.endRefreshing()
        #endif
    }

    /// Ensures a WebKit dialog completion handler is called exactly once, even
    /// when a presented alert is declined or dismissed without a button tap.
    final class OnceAnswer: @unchecked Sendable {
        private let lock = NSLock()
        private var fallback: (@MainActor @Sendable () -> Void)?

        @MainActor
        init(otherwise: @escaping @MainActor @Sendable () -> Void) {
            self.fallback = otherwise
        }

        @MainActor
        func answer(_ perform: () -> Void) {
            guard takeFallback() != nil else { return }
            perform()
        }

        private func takeFallback() -> (@MainActor @Sendable () -> Void)? {
            lock.withLock {
                defer { fallback = nil }
                return fallback
            }
        }

        deinit {
            guard let fallback = takeFallback() else { return }
            Task { @MainActor in fallback() }
        }
    }

    #if os(iOS)
    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
        ask(message, [("OK", .default, { _ in completionHandler() })], otherwise: completionHandler)
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        ask(message, [("Cancel", .cancel, { _ in completionHandler(false) }), ("OK", .default, { _ in completionHandler(true) })],
            otherwise: { completionHandler(false) })
    }

    public func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (String?) -> Void) {
        ask(prompt, field: defaultText ?? "", [("Cancel", .cancel, { _ in completionHandler(nil) }), ("OK", .default, { completionHandler($0.textFields?.first?.text) })],
            otherwise: { completionHandler(nil) })
    }

    // WebKit must be answered exactly once, also when nothing can be shown or
    // the alert is dismissed programmatically without tapping a button.
    private func ask(_ message: String, field: String? = nil, _ choices: [(String, UIAlertAction.Style, (UIAlertController) -> Void)], otherwise: @escaping @MainActor @Sendable () -> Void) {
        var top = web.window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        guard !choices.isEmpty, let top, top.viewIfLoaded?.window != nil, !top.isBeingDismissed, !top.isBeingPresented, top.transitionCoordinator == nil else {
            return otherwise()
        }
        let once = OnceAnswer(otherwise: otherwise)
        let panel = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        if let field { panel.addTextField { $0.text = field } }
        for (title, style, answer) in choices {
            panel.addAction(UIAlertAction(title: title, style: style) { [unowned panel] _ in
                once.answer { answer(panel) }
            })
        }
        top.present(panel, animated: true)
    }
    #elseif os(macOS)
    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
        let panel = NSAlert()
        panel.messageText = message
        panel.runModal()
        completionHandler()
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        let panel = NSAlert()
        panel.messageText = message
        panel.addButton(withTitle: "OK")
        panel.addButton(withTitle: "Cancel")
        completionHandler(panel.runModal() == .alertFirstButtonReturn)
    }
    #endif
}
