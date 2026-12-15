import Foundation
import OSLog
import WidgetKit

/// The sizes a widget comes in, by the names Ruby knows them by.
public enum WidgetSize: String, CaseIterable, Sendable {
    case small, medium, large, extraLarge, accessoryCircular, accessoryRectangular, accessoryInline

    var family: WidgetFamily? {
        switch self {
        case .small: .systemSmall
        case .medium: .systemMedium
        case .large: .systemLarge
        case .extraLarge: .systemExtraLarge
        #if os(iOS)
        case .accessoryCircular: .accessoryCircular
        case .accessoryRectangular: .accessoryRectangular
        case .accessoryInline: .accessoryInline
        #else
        default: nil
        #endif
        }
    }

    init(_ family: WidgetFamily) {
        self = Self.allCases.first { $0.family == family } ?? .small
    }
}

/// An app's widgets: where their snapshots are kept, which there are, and
/// what a tap on one may open.
///
///     Widgets(group: "group.com.example.Shop", scheme: "com.example.shop",
///             kinds: ["stock": [.small, .medium]], opens: ["product"])
///
/// The widget "stock" is drawn by the Ruby screen stock_widget.
public struct Widgets {
    public let snapshots: WidgetSnapshots
    /// The app's own URL scheme.
    public let scheme: String
    public let kinds: [String: [WidgetSize]]
    /// What a tap, or anyone's link, may open: Ruby screens by name,
    /// "swift:Name", and "page:/path" for an address and those under it.
    public let opens: Set<String>
    /// Changes that come within this many seconds are drawn as one.
    public let wait: TimeInterval
    let reload: (String) -> Void

    private static let defaultWait: TimeInterval = 2

    private static func sanitizedWait(_ wait: TimeInterval) -> TimeInterval {
        guard wait.isFinite, wait >= 0 else { return defaultWait }
        return wait == 0 ? 0 : wait
    }

    public init(group: String, scheme: String, kinds: [String: [WidgetSize]], opens: Set<String> = []) {
        self.init(snapshots: WidgetSnapshots(group: group), scheme: scheme, kinds: kinds, opens: opens, wait: Self.defaultWait) {
            WidgetCenter.shared.reloadTimelines(ofKind: $0)
        }
    }

    init(snapshots: WidgetSnapshots, scheme: String, kinds: [String: [WidgetSize]], opens: Set<String>, wait: TimeInterval, reload: @escaping (String) -> Void) {
        self.snapshots = snapshots
        self.scheme = scheme
        self.kinds = kinds
        self.opens = opens
        self.wait = Self.sanitizedWait(wait)
        self.reload = reload
    }

    /// Draw every widget with `render`, which answers with a screen's JSON or
    /// nil, and tell iOS of those that changed. What was kept for another
    /// `owner`, an account's database, is forgotten first. `steadfast` goes on
    /// past a widget that cannot be drawn. Returns `false` when clearing or
    /// claiming widget ownership for a new account fails.
    @discardableResult
    func draw(owner: String, steadfast: Bool = true, render: (Route) -> String?) -> Bool {
        guard snapshots.available else { return true }
        let afresh = !snapshots.belongs(to: owner)
        let ordered = kinds.sorted(by: { $0.key < $1.key })
        var toReload: Set<String> = afresh ? Set(ordered.map(\.key)) : []
        defer {
            for (name, _) in ordered where toReload.contains(name) {
                reload(name)
            }
        }
        if afresh {
            guard snapshots.clear(), snapshots.give(to: owner) else { return false }
        }
        for (name, sizes) in ordered {
            for size in sizes {
                guard let drawn = render(Route(name + "_widget", ["family": size.rawValue])) else {
                    Self.log.error("The widget \(name, privacy: .public) could not be drawn")
                    if steadfast { continue }
                    return true
                }
                if snapshots.write(drawn, widget: name, size: size) == .changed {
                    toReload.insert(name)
                }
            }
        }
        return true
    }

    /// Nothing is kept, and iOS is told to show none of it.
    @discardableResult
    func forget() -> Bool {
        let cleared = snapshots.clear()
        kinds.keys.sorted().forEach(reload)
        return cleared
    }

    static let log = Logger(subsystem: "InstantRecordNative", category: "widgets")
}
