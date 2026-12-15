import CryptoKit
import Darwin
import Foundation
import OSLog

/// What the widgets' process draws from: one JSON file for each widget and
/// size, in a folder the app and the extension share (an App Group).
public struct WidgetSnapshots: Sendable {
    public enum Written: Equatable, Sendable { case changed, same, refused }

    /// iOS gives a widget about 30 MB for everything.
    static let limit = 128 * 1024
    static let depth = 40
    private static let ownerLimit = 64
    let folder: URL?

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

    private static func screen(_ data: Data) -> Node? {
        guard data.count <= limit, let node = try? Node(jsonData: data),
              node.kind == "screen", shallow(node, depth) else { return nil }
        return node
    }

    private static func shallow(_ node: Node, _ left: Int) -> Bool {
        left > 0 && node.children.allSatisfy { shallow($0, left - 1) }
    }
}
