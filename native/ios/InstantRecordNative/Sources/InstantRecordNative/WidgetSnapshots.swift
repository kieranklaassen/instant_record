import CryptoKit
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

    public init(group: String, scheme: String, kinds: [String: [WidgetSize]], opens: Set<String> = []) {
        self.init(snapshots: WidgetSnapshots(group: group), scheme: scheme, kinds: kinds, opens: opens, wait: 2) {
            WidgetCenter.shared.reloadTimelines(ofKind: $0)
        }
    }

    init(snapshots: WidgetSnapshots, scheme: String, kinds: [String: [WidgetSize]], opens: Set<String>, wait: TimeInterval, reload: @escaping (String) -> Void) {
        self.snapshots = snapshots
        self.scheme = scheme
        self.kinds = kinds
        self.opens = opens
        self.wait = wait
        self.reload = reload
    }

    /// Draw every widget with `render`, which answers with a screen's JSON or
    /// nil, and tell iOS of those that changed. What was kept for another
    /// `owner`, an account's database, is forgotten first. `steadfast` goes on
    /// past a widget that cannot be drawn.
    func draw(owner: String, steadfast: Bool = true, render: (Route) -> String?) {
        guard snapshots.available else { return }
        let afresh = !snapshots.belongs(to: owner)
        if afresh {
            snapshots.clear()
            snapshots.give(to: owner)
        }
        for (name, sizes) in kinds.sorted(by: { $0.key < $1.key }) {
            var changed = afresh
            for size in sizes {
                let drawn = render(Route(name + "_widget", ["family": size.rawValue]))
                if drawn == nil {
                    Self.log.error("The widget \(name, privacy: .public) could not be drawn")
                    if !steadfast { return }
                }
                if let drawn, snapshots.write(drawn, widget: name, size: size) == .changed { changed = true }
            }
            if changed { reload(name) }
        }
    }

    /// Nothing is kept, and iOS is told to show none of it.
    func forget() {
        snapshots.clear()
        kinds.keys.sorted().forEach(reload)
    }

    static let log = Logger(subsystem: "InstantRecordNative", category: "widgets")
}

/// What the widgets' process draws from: one JSON file for each widget and
/// size, in a folder the app and the extension share (an App Group).
public struct WidgetSnapshots {
    public enum Written { case changed, same, refused }

    /// iOS gives a widget about 30 MB for everything.
    static let limit = 128 * 1024
    static let depth = 40
    private let folder: URL?

    /// With no such group, as in a build that was not signed with it, nothing
    /// is written and nothing is read.
    public init(group: String) {
        self.init(folder: FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group))
    }

    init(folder: URL?) {
        self.folder = folder?.appending(path: "InstantRecordWidgets", directoryHint: .isDirectory)
    }

    public var available: Bool { folder != nil }

    /// Keeps `json`, a screen as Ruby writes it, unless it is the one there.
    /// What is not a screen or is too large is refused, and the last good one stays.
    @discardableResult
    public func write(_ json: String, widget: String, size: WidgetSize) -> Written {
        let data = Data(json.utf8)
        guard let folder, let file = file(widget, size) else { return .refused }
        guard Self.screen(data) != nil else {
            Widgets.log.error("The widget \(widget, privacy: .public) is too large or is not a screen")
            return .refused
        }
        if (try? Data(contentsOf: file)) == data { return .same }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Readable on a locked phone, whose lock screen shows it.
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return .changed
        } catch {
            Widgets.log.error("The widget \(widget, privacy: .public) could not be kept: \(error.localizedDescription, privacy: .public)")
            return .refused
        }
    }

    public func read(widget: String, size: WidgetSize) -> Node? {
        guard let file = file(widget, size),
              let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= Self.limit,
              let data = try? Data(contentsOf: file) else { return nil }
        return Self.screen(data)
    }

    private var owner: URL? { folder?.appending(path: "owner") }
    private static func mark(_ owner: String) -> Data { Data(SHA256.hash(data: Data(owner.utf8)).map { String(format: "%02x", $0) }.joined().utf8) }

    func belongs(to name: String) -> Bool { owner.flatMap { try? Data(contentsOf: $0) } == Self.mark(name) }

    func give(to name: String) {
        guard let folder, let owner else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Self.mark(name).write(to: owner, options: .atomic)
    }

    /// Forgets every snapshot. `AppHost.clearWidgets` also has iOS stop
    /// showing them.
    func clear() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func file(_ widget: String, _ size: WidgetSize) -> URL? {
        // A file's name and no path.
        guard let first = widget.first, "a"..."z" ~= first, widget.count <= 64,
              widget.allSatisfy({ "a"..."z" ~= $0 || "0"..."9" ~= $0 || $0 == "_" }) else { return nil }
        return folder?.appending(path: "\(widget).\(size.rawValue).json")
    }

    private static func screen(_ data: Data) -> Node? {
        guard data.count <= limit, let node = try? JSONDecoder().decode(Node.self, from: data),
              node.kind == "screen", shallow(node, depth) else { return nil }
        return node
    }

    private static func shallow(_ node: Node, _ left: Int) -> Bool {
        left > 0 && node.children.allSatisfy { shallow($0, left - 1) }
    }
}
