import Foundation
import SwiftUI

/// SwiftUI `ViewModifier` steps for `ScrollAndSearchModifiers`.
@MainActor
struct OnScrollVisibilityStep: ViewModifier {
    private final class StateBox {
        var dispatcher = ScrollAndSearchModifiers.ScrollVisibilityDispatcher()
    }

    let spec: ScrollAndSearchModifiers.ScrollVisibilitySpec
    let perform: (String, [String: String]) -> Void
    @State private var state = StateBox()

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollVisibilityChange(threshold: spec.threshold) { visible in
                state.dispatcher.handle(spec: spec, visible: visible, perform: perform)
            }
        } else {
            content
        }
    }
}

@MainActor
struct OnScrollTargetVisibilityStep: ViewModifier {
    private final class StateBox {
        var dispatcher = ScrollAndSearchModifiers.ScrollTargetVisibilityDispatcher()
    }

    let spec: ScrollAndSearchModifiers.ScrollVisibilitySpec
    let perform: (String, [String: String]) -> Void
    @State private var state = StateBox()

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollTargetVisibilityChange(idType: String.self, threshold: spec.threshold) { ids in
                state.dispatcher.handle(spec: spec, ids: ids, perform: perform)
            }
        } else {
            content
        }
    }
}

@MainActor
struct OnScrollGeometryStep: ViewModifier {
    private final class StateBox {
        var dispatcher = ScrollAndSearchModifiers.ScrollGeometryDispatcher()
    }

    let spec: ScrollAndSearchModifiers.ScrollGeometrySpec
    let perform: (String, [String: String]) -> Void
    @State private var state = StateBox()

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollGeometryChange(
                for: ScrollAndSearchModifiers.QuantizedScrollGeometry?.self,
                of: { geometry in ScrollAndSearchModifiers.QuantizedScrollGeometry(geometry) }
            ) { _, newGeometry in
                state.dispatcher.handle(spec: spec, geometry: newGeometry, perform: perform)
            }
        } else {
            content
        }
    }
}

@MainActor
struct OnScrollPhaseStep: ViewModifier {
    private final class StateBox {
        var dispatcher = ScrollAndSearchModifiers.ScrollPhaseDispatcher()
    }

    let spec: ScrollAndSearchModifiers.ScrollPhaseSpec
    let perform: (String, [String: String]) -> Void
    @State private var state = StateBox()

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollPhaseChange { oldPhase, newPhase in
                state.dispatcher.handle(
                    spec: spec,
                    old: ScrollAndSearchModifiers.ScrollPhaseValue(oldPhase),
                    new: ScrollAndSearchModifiers.ScrollPhaseValue(newPhase),
                    perform: perform
                )
            }
        } else {
            content
        }
    }
}

@MainActor
struct OnGeometryStep: ViewModifier {
    private final class StateBox {
        var dispatcher = ScrollAndSearchModifiers.GeometryDispatcher()
    }

    let spec: ScrollAndSearchModifiers.GeometrySpec
    let perform: (String, [String: String]) -> Void
    @State private var state = StateBox()

    func body(content: Content) -> some View {
        content.onGeometryChange(
            for: ScrollAndSearchModifiers.QuantizedSize?.self,
            of: { proxy in ScrollAndSearchModifiers.QuantizedSize(cgSize: proxy.size) }
        ) { newSize in
            state.dispatcher.handle(spec: spec, size: newSize, perform: perform)
        }
    }
}

@MainActor
struct FindNavigatorStep: ViewModifier {
    private struct Observation: Equatable {
        let route: Route
        let local: String
        let desired: Bool
    }

    let spec: ScrollAndSearchModifiers.FindNavigatorSpec
    let route: Route
    let host: AppHost
    @State private var isPresented = false

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        if #available(iOS 16, macOS 26, *) {
            let box = host.locals.of(route).box(spec.local)
            let observation = Observation(route: route, local: spec.local, desired: spec.isPresented(for: box.value))
            content
                .findNavigator(isPresented: $isPresented)
                .onChange(of: observation, initial: true) { _, next in
                    if isPresented != next.desired {
                        isPresented = next.desired
                    }
                }
                .onChange(of: isPresented) { _, now in
                    let liveBox = host.locals.of(route).box(spec.local)
                    if let next = spec.nextStoredValue(presented: now, currentStoredValue: liveBox.value) {
                        host.write(next, to: spec.local, on: route, moving: false)
                    }
                }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

@available(iOS 18, macOS 15, *)
@MainActor
private struct SearchFocusedAvailableStep: ViewModifier {
    private struct Observation: Equatable {
        let route: Route
        let local: String
        let desired: Bool
    }

    let spec: InteractiveModifiers.FocusSpec
    let route: Route
    let host: AppHost
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        #if os(iOS) || os(macOS) || os(visionOS)
        let box = host.locals.of(route).box(spec.local)
        let observation = Observation(route: route, local: spec.local, desired: spec.isFocused(for: box.value))
        content
            .searchFocused($isFocused)
            .onAppear {
                let liveBox = host.locals.of(route).box(spec.local)
                let currentDesired = spec.isFocused(for: liveBox.value)
                if isFocused != currentDesired {
                    isFocused = currentDesired
                }
            }
            .onChange(of: observation) { _, next in
                if isFocused != next.desired {
                    isFocused = next.desired
                }
            }
            .onChange(of: isFocused) { _, now in
                let liveBox = host.locals.of(route).box(spec.local)
                if let next = spec.nextStoredValue(focused: now, currentStoredValue: liveBox.value) {
                    host.write(next, to: spec.local, on: route, moving: false)
                }
            }
        #else
        content
        #endif
    }
}

@MainActor
struct SearchFocusedStep: ViewModifier {
    let spec: InteractiveModifiers.FocusSpec
    let route: Route
    let host: AppHost

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.modifier(SearchFocusedAvailableStep(spec: spec, route: route, host: host))
        } else {
            content
        }
    }
}

#if os(iOS) || os(macOS) || os(visionOS)
@available(iOS 26, macOS 26, visionOS 26, *)
@MainActor
struct SearchSelectionAvailableStep: ViewModifier {
    struct Observation: Equatable {
        let route: Route
        let local: String
        let stored: String
    }

    let spec: ScrollAndSearchModifiers.SearchSelectionSpec
    let node: Node?
    let route: Route
    let host: AppHost
    @State private var selection: TextSelection?

    var currentSearchText: String {
        guard let searchBar = node?.children(of: "search-bar").last else { return "" }
        let name = searchBar.prop("name")
        return host.typed[route]?[name] ?? searchBar.prop("value")
    }

    var currentObservation: Observation {
        let box = host.locals.of(route).box(spec.local)
        return Observation(route: route, local: spec.local, stored: box.value)
    }

    @discardableResult
    func syncSelection(from next: Observation, current: inout TextSelection?) -> Bool {
        let desired = spec.resolvedSelection(storedValue: next.stored, in: currentSearchText)
        guard current?.indices != desired?.indices else { return false }
        current = desired
        return true
    }

    func handleSelectionChange(_ now: TextSelection?) {
        let liveBox = host.locals.of(route).box(spec.local)
        if let next = spec.nextStoredValue(
            selection: now,
            currentStoredValue: liveBox.value,
            in: currentSearchText
        ) {
            host.write(next, to: spec.local, on: route, moving: false)
        }
    }

    func body(content: Content) -> some View {
        let observation = currentObservation
        content
            .searchSelection($selection)
            .onChange(of: observation, initial: true) { _, next in
                syncSelection(from: next, current: &selection)
            }
            .onChange(of: selection) { _, now in
                handleSelectionChange(now)
            }
    }
}
#endif

@MainActor
struct SearchSelectionStep: ViewModifier {
    let spec: ScrollAndSearchModifiers.SearchSelectionSpec
    let node: Node?
    let route: Route
    let host: AppHost

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS) || os(visionOS)
        if #available(iOS 26, macOS 26, visionOS 26, *) {
            content.modifier(SearchSelectionAvailableStep(spec: spec, node: node, route: route, host: host))
        } else {
            content
        }
        #else
        content
        #endif
    }
}
