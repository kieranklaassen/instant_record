import CryptoKit
import Darwin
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

/// What the widgets' process draws from: one JSON file for each widget and
/// size, in a folder the app and the extension share (an App Group).
public struct WidgetSnapshots: Sendable {
    public enum Written: Equatable, Sendable { case changed, same, refused }

    /// iOS gives a widget about 30 MB for everything.
    static let limit = 128 * 1024
    static let depth = 40
    private static let ownerLimit = 64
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
        guard folder != nil, let name = fileName(widget, size) else { return .refused }
        guard json.utf8.count <= Self.limit else {
            Widgets.log.error("The widget \(widget, privacy: .public) is too large or is not a screen")
            return .refused
        }
        let data = Data(json.utf8)
        guard Self.screen(data) != nil else {
            Widgets.log.error("The widget \(widget, privacy: .public) is too large or is not a screen")
            return .refused
        }
        guard let dirFD = openFolderForWrite() else {
            Widgets.log.error("The widget \(widget, privacy: .public) target is not a regular file")
            return .refused
        }
        defer { Darwin.close(dirFD) }

        let existingFD = Darwin.openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if existingFD >= 0 {
            defer { Darwin.close(existingFD) }
            var st = stat()
            guard Darwin.fstat(existingFD, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
                Widgets.log.error("The widget \(widget, privacy: .public) target is not a regular file")
                return .refused
            }
            if st.st_size == off_t(data.count),
               Self.readRegularData(fd: existingFD, expectedSize: Int(st.st_size), maxBytes: Self.limit) == data {
                return .same
            }
        } else if errno != ENOENT {
            Widgets.log.error("The widget \(widget, privacy: .public) target is not a regular file")
            return .refused
        }

        guard Self.writeAtomically(data, named: name, in: dirFD) else {
            Widgets.log.error("The widget \(widget, privacy: .public) could not be kept")
            return .refused
        }
        return .changed
    }

    public func read(widget: String, size: WidgetSize) -> Node? {
        guard let name = fileName(widget, size),
              let data = readRegularFile(named: name, maxBytes: Self.limit) else { return nil }
        return Self.screen(data)
    }

    private static func mark(_ owner: String) -> Data { Data(SHA256.hash(data: Data(owner.utf8)).map { String(format: "%02x", $0) }.joined().utf8) }

    func belongs(to name: String) -> Bool {
        readRegularFile(named: "owner", maxBytes: Self.ownerLimit) == Self.mark(name)
    }

    @discardableResult
    func give(to name: String) -> Bool {
        guard let dirFD = openFolderForWrite() else { return false }
        defer { Darwin.close(dirFD) }
        var st = stat()
        if Darwin.fstatat(dirFD, "owner", &st, AT_SYMLINK_NOFOLLOW) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFREG else { return false }
        } else if errno != ENOENT {
            return false
        }
        return Self.writeAtomically(Self.mark(name), named: "owner", in: dirFD)
    }

    /// Forgets every snapshot. `AppHost.clearWidgets` also has iOS stop
    /// showing them.
    @discardableResult
    func clear() -> Bool {
        guard let folder else { return true }
        let path = Self.posixPath(folder)
        do {
            try FileManager.default.removeItem(atPath: path)
            return true
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
            return true
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return true
        } catch {
            Widgets.log.error("Could not clear widget snapshots: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func fileName(_ widget: String, _ size: WidgetSize) -> String? {
        // A file's name and no path.
        guard let first = widget.first, "a"..."z" ~= first, widget.count <= 64,
              widget.allSatisfy({ "a"..."z" ~= $0 || "0"..."9" ~= $0 || $0 == "_" }) else { return nil }
        return "\(widget).\(size.rawValue).json"
    }

    private static func posixPath(_ url: URL) -> String {
        var path = url.path(percentEncoded: false)
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    private func openFolder() -> Int32? {
        guard let folder else { return nil }
        let fd = Darwin.open(Self.posixPath(folder), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        return fd >= 0 ? fd : nil
    }

    static let classCProtection: Int32 = 3

    static func ensureClassCProtection(
        getClass: () -> Int32,
        setClass: (Int32) -> Int32,
        lastError: () -> Int32 = { errno }
    ) -> Bool {
        let current = getClass()
        if current == classCProtection {
            return true
        }
        if current < 0 {
            let err = lastError()
            if err == ENOTSUP || err == EOPNOTSUPP {
                return true
            }
        }
        if setClass(classCProtection) == 0 {
            return true
        }
        let err = lastError()
        return err == ENOTSUP || err == EOPNOTSUPP
    }

    #if os(iOS)
    private static func ensureClassCProtection(on fd: Int32) -> Bool {
        ensureClassCProtection(
            getClass: { Darwin.fcntl(fd, F_GETPROTECTIONCLASS) },
            setClass: { Darwin.fcntl(fd, F_SETPROTECTIONCLASS, $0) }
        )
    }
    #endif

    private func openFolderForWrite() -> Int32? {
        guard let folder else { return nil }
        let path = Self.posixPath(folder)
        let fd: Int32
        let existing = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if existing >= 0 {
            fd = existing
        } else {
            guard errno == ENOENT else { return nil }
            do {
                #if os(iOS)
                let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
                #else
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                #endif
            } catch {
                return nil
            }
            let created = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard created >= 0 else { return nil }
            fd = created
        }
        #if os(iOS)
        if !Self.ensureClassCProtection(on: fd) {
            Darwin.close(fd)
            return nil
        }
        #endif
        return fd
    }

    private static func writeAtomically(_ data: Data, named name: String, in dirFD: Int32) -> Bool {
        let tempName = ".\(name).\(UUID().uuidString).tmp"
        let fd = Darwin.openat(dirFD, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        var published = false
        defer {
            if !published {
                _ = Darwin.unlinkat(dirFD, tempName, 0)
            }
        }
        #if os(iOS)
        if !ensureClassCProtection(on: fd) {
            Darwin.close(fd)
            return false
        }
        #endif
        let written = data.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return true }
            var offset = 0
            while offset < rawBuffer.count {
                let count = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if count > 0 {
                    offset += count
                } else if count < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        guard Darwin.close(fd) == 0, written else { return false }
        guard Darwin.renameat(dirFD, tempName, dirFD, name) == 0 else { return false }
        published = true
        return true
    }

    private func readRegularFile(named name: String, maxBytes: Int) -> Data? {
        guard let dirFD = openFolder() else { return nil }
        defer { Darwin.close(dirFD) }
        let fd = Darwin.openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 0,
              st.st_size <= off_t(maxBytes) else { return nil }
        return Self.readRegularData(fd: fd, expectedSize: Int(st.st_size), maxBytes: maxBytes)
    }

    private static func readRegularData(fd: Int32, expectedSize: Int, maxBytes: Int) -> Data? {
        var out = Data()
        out.reserveCapacity(expectedSize)
        return withUnsafeTemporaryAllocation(byteCount: min(maxBytes + 1, 4096), alignment: 1) { buffer in
            guard let base = buffer.baseAddress else { return nil }
            while true {
                let remaining = (maxBytes + 1) - out.count
                let toRead = min(buffer.count, remaining)
                let count = Darwin.read(fd, base, toRead)
                if count > 0 {
                    out.append(base.assumingMemoryBound(to: UInt8.self), count: count)
                    if out.count > maxBytes { return nil }
                } else if count == 0 {
                    return out
                } else if errno == EINTR {
                    continue
                } else {
                    return nil
                }
            }
        }
    }

    private static func screen(_ data: Data) -> Node? {
        guard data.count <= limit, let node = try? Node(jsonData: data),
              node.kind == "screen", shallow(node, depth) else { return nil }
        return node
    }

    private static func shallow(_ node: Node, _ left: Int) -> Bool {
        left > 0 && node.children.allSatisfy { shallow($0, left - 1) }
    }
}
