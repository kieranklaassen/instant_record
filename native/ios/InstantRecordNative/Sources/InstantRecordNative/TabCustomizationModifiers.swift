import Foundation
import SwiftUI

/// Key namespacing for persisted `.tabViewCustomization` storage on `tab_view`.
enum TabCustomizationSpec {
    nonisolated static let storagePrefix = "instant_record.tab_customization."
    nonisolated static let disabledSentinelKey = "instant_record.tab_customization_disabled"

    /// Returns a namespaced `UserDefaults` key for a non-empty single-token identifier,
    /// or `nil` if empty or containing whitespace or newlines.
    nonisolated static func storageKey(_ raw: String) -> String? {
        guard !raw.isEmpty,
              !FocusScopeAndClipboardModifiers.containsNewline(raw),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw,
              !raw.contains(where: \.isWhitespace) else {
            return nil
        }
        return storagePrefix + raw
    }
}

/// Attaches `.tabViewCustomization` backed by `@AppStorage` on iOS 18+ / macOS 15+ while
/// preserving structural view identity when customization is toggled on or off.
struct TabViewCustomizationModifier: ViewModifier {
    let storageKey: String?
    let store: UserDefaults?
    private let observeBinding: (@MainActor (Any?) -> Void)?

    init(storageKey: String?, store: UserDefaults? = nil) {
        self.storageKey = storageKey
        self.store = store
        self.observeBinding = nil
    }

    #if os(iOS) || os(macOS) || os(visionOS)
    @available(iOS 18, macOS 15, visionOS 2, *)
    init(
        storageKey: String?,
        store: UserDefaults? = nil,
        observe: @escaping @MainActor (Binding<TabViewCustomization>?) -> Void
    ) {
        self.storageKey = storageKey
        self.store = store
        self.observeBinding = { raw in
            observe(raw as? Binding<TabViewCustomization>)
        }
    }
    #endif

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS) || os(visionOS)
        if #available(iOS 18, macOS 15, visionOS 2, *) {
            content.modifier(TabViewCustomizationStorageModifier(storageKey: storageKey, store: store, observeBinding: observeBinding))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if os(iOS) || os(macOS) || os(visionOS)
@available(iOS 18, macOS 15, visionOS 2, *)
private struct TabViewCustomizationStorageModifier: ViewModifier {
    let storageKey: String?
    let observeBinding: (@MainActor (Any?) -> Void)?
    @AppStorage private var customization: TabViewCustomization

    init(storageKey: String?, store: UserDefaults?, observeBinding: (@MainActor (Any?) -> Void)? = nil) {
        self.storageKey = storageKey
        self.observeBinding = observeBinding
        _customization = AppStorage(
            wrappedValue: TabViewCustomization(),
            storageKey ?? TabCustomizationSpec.disabledSentinelKey,
            store: store
        )
    }

    func body(content: Content) -> some View {
        let binding: Binding<TabViewCustomization>? = storageKey != nil ? $customization : nil
        let _ = observeBinding?(binding)
        return content.tabViewCustomization(binding)
    }
}
#endif
