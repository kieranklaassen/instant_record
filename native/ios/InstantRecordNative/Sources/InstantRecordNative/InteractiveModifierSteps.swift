import SwiftUI

/// SwiftUI `ViewModifier` steps for `InteractiveModifiers`.
@MainActor
struct OnChangeStep: ViewModifier {
    private struct Observation: Equatable {
        let route: Route
        let local: String
        let value: String
    }

    let spec: InteractiveModifiers.OnChangeSpec
    let route: Route
    let host: AppHost
    let args: [String: String]

    func body(content: Content) -> some View {
        let box = host.locals.of(route).box(spec.local)
        let observation = Observation(route: route, local: spec.local, value: box.value)
        content.onChange(of: observation, initial: false) { old, new in
            guard old.route == new.route, old.local == new.local, old.value != new.value else { return }
            host.perform(spec.action, args: args, values: spec.values(old: old.value, new: new.value), on: route)
        }
    }
}

@MainActor
struct FocusedSyncModifier: ViewModifier {
    let spec: InteractiveModifiers.FocusSpec
    let route: Route
    let host: AppHost
    let isDefault: Bool
    var isFocused: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        let box = host.locals.of(route).box(spec.local)
        let desired = spec.isFocused(for: box.value)
        content
            .focused(isFocused)
            .onAppear {
                let liveBox = host.locals.of(route).box(spec.local)
                let currentDesired = spec.isFocused(for: liveBox.value)
                if isDefault {
                    if currentDesired && !isFocused.wrappedValue {
                        isFocused.wrappedValue = true
                    } else if isFocused.wrappedValue,
                              let next = spec.nextStoredValue(focused: true, currentStoredValue: liveBox.value) {
                        host.write(next, to: spec.local, on: route, moving: false)
                    }
                } else if isFocused.wrappedValue != currentDesired {
                    isFocused.wrappedValue = currentDesired
                }
            }
            .onChange(of: desired) { _, next in
                if isFocused.wrappedValue != next {
                    isFocused.wrappedValue = next
                }
            }
            .onChange(of: isFocused.wrappedValue) { _, now in
                let liveBox = host.locals.of(route).box(spec.local)
                if let next = spec.nextStoredValue(focused: now, currentStoredValue: liveBox.value) {
                    host.write(next, to: spec.local, on: route, moving: false)
                }
            }
    }
}

@MainActor
struct FocusStep: ViewModifier {
    let plan: InteractiveModifiers.FocusStylePlan
    let route: Route
    let host: AppHost
    @FocusState private var isFocused: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if let spec = plan.focusSpec {
            if plan.isDefault {
                content
                    .modifier(FocusedSyncModifier(spec: spec, route: route, host: host, isDefault: true, isFocused: $isFocused))
                    .defaultFocus($isFocused, true)
            } else {
                content
                    .modifier(FocusedSyncModifier(spec: spec, route: route, host: host, isDefault: false, isFocused: $isFocused))
            }
        } else if plan.isDefault {
            content
                .focused($isFocused)
                .defaultFocus($isFocused, true)
        } else {
            content
        }
    }
}

@MainActor
struct DropDestinationStep: ViewModifier {
    let spec: InteractiveModifiers.DropDestinationSpec
    let perform: (String, [String: String]) -> Void

    func body(content: Content) -> some View {
        content.dropDestination(for: String.self) { items, location in
            spec.handle(items: items, location: location, perform: perform)
        }
    }
}

@MainActor
struct OnContinuousHoverStep: ViewModifier {
    private final class StateBox {
        var dispatcher = InteractiveModifiers.HoverDispatcher()
    }

    let spec: InteractiveModifiers.ContinuousHoverSpec
    let perform: (String, [String: String]) -> Void
    @State private var state = StateBox()

    func body(content: Content) -> some View {
        content.onContinuousHover(coordinateSpace: .local) { phase in
            state.dispatcher.handle(spec: spec, phase: phase, perform: perform)
        }
    }
}
