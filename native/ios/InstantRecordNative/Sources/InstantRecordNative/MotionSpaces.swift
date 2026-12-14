import SwiftUI

/// What a screen's elements share: the space their geometry is matched in.
private struct MotionSpaceKey: EnvironmentKey { static let defaultValue: Namespace.ID? = nil }

/// What a stack's screens share: the space a zoom happens in, and the places
/// a row on show zooms into.
final class Zooms {
    private var shown: [Route: Int] = [:]
    func contains(_ route: Route) -> Bool { (shown[route] ?? 0) > 0 }
    func came(_ route: Route) { shown[route, default: 0] += 1 }
    func went(_ route: Route) { shown[route] = contains(route) && shown[route] != 1 ? shown[route]! - 1 : nil }
}

private struct ZoomSpaceKey: EnvironmentKey { static var defaultValue: (space: Namespace.ID, zooms: Zooms)? { nil } }

extension EnvironmentValues {
    var motionSpace: Namespace.ID? {
        get { self[MotionSpaceKey.self] }
        set { self[MotionSpaceKey.self] = newValue }
    }

    var zoomSpace: (space: Namespace.ID, zooms: Zooms)? {
        get { self[ZoomSpaceKey.self] }
        set { self[ZoomSpaceKey.self] = newValue }
    }
}

/// Around a screen.
struct MotionScreen: ViewModifier {
    @Namespace private var space
    func body(content: Content) -> some View { content.environment(\.motionSpace, space) }
}

/// Around a navigation stack.
struct ZoomStack: ViewModifier {
    @Namespace private var space
    @State private var zooms = Zooms()
    func body(content: Content) -> some View { content.environment(\.zoomSpace, (space, zooms)) }
}

/// On a place pushed over another: out of the row that leads to it, when that
/// row said so. Decided once, so that the place is not made anew while open.
struct ZoomArrival: ViewModifier {
    let route: Route
    @Environment(\.zoomSpace) private var zoom
    private final class Once { var zooms: Bool? }
    @State private var once = Once()

    private var zooms: Bool {
        if let zooms = once.zooms { return zooms }
        let found = zoom?.zooms.contains(route) ?? false
        once.zooms = found
        return found
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18, *), zooms, let zoom {
            content.navigationTransition(.zoom(sourceID: route, in: zoom.space))
        } else {
            content
        }
        #else
        content
        #endif
    }
}
