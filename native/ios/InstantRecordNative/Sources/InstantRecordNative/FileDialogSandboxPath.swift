import CoreTransferable
import Foundation
import UniformTypeIdentifiers
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Transferable export document and symlink-confined sandbox path resolution
/// for `FileDialogModifiers`.
extension FileDialogModifiers {
    /// Plain UTF-8 text/data payload exported via SwiftUI's `Transferable`
    /// `fileExporter` overload (avoids deprecated `FileDocument` overloads).
    struct ExportedTextDocument: Transferable, Equatable, Sendable {
        let text: String
        let contentType: FileContentType

        nonisolated var utf8Data: Data {
            Data(text.utf8)
        }

        static var transferRepresentation: some TransferRepresentation {
            DataRepresentation(exportedContentType: .json) { $0.utf8Data }
                .exportingCondition { $0.contentType == .json }
            DataRepresentation(exportedContentType: .commaSeparatedText) { $0.utf8Data }
                .exportingCondition { $0.contentType == .csv }
            DataRepresentation(exportedContentType: .tabSeparatedText) { $0.utf8Data }
                .exportingCondition { $0.contentType == .tsv }
            DataRepresentation(exportedContentType: .html) { $0.utf8Data }
                .exportingCondition { $0.contentType == .html }
            DataRepresentation(exportedContentType: .xml) { $0.utf8Data }
                .exportingCondition { $0.contentType == .xml }
            DataRepresentation(exportedContentType: .utf8PlainText) { $0.utf8Data }
                .exportingCondition { $0.contentType == .utf8Text }
            DataRepresentation(exportedContentType: .plainText) { $0.utf8Data }
                .exportingCondition { $0.contentType == .plainText }
            DataRepresentation(exportedContentType: .data) { $0.utf8Data }
                .exportingCondition { $0.contentType == .data }
        }
    }

    /// A validated relative file path confined strictly to one of the app's
    /// sandbox roots (`documents`, `caches`, or `temporary`).
    struct SandboxFilePath: Equatable, Sendable {
        private nonisolated static let maxSymlinkHops = 40

        private enum SymlinkProbe {
            case symlink(String)
            case notSymlink
            case missing
            case error
        }

        let root: DropAndDialogModifiers.FileDialogDirectory
        let components: [String]

        /// Parses `<root>/<component>(/<component>)*`, rejecting absolute
        /// paths, empty segments, `.`, `..`, backslashes, colons, NULs, and
        /// control characters.
        nonisolated static func parse(_ raw: String) -> SandboxFilePath? {
            guard FileDialogModifiers.isTrimmedSingleLine(raw) else { return nil }
            let segments = raw.split(separator: "/", omittingEmptySubsequences: false)
            guard segments.count >= 2 else { return nil }
            guard let root = DropAndDialogModifiers.fileDialogDirectory(String(segments[0])) else {
                return nil
            }
            var components: [String] = []
            components.reserveCapacity(segments.count - 1)
            for segment in segments.dropFirst() {
                let name = String(segment)
                guard FileDialogModifiers.isSafePathComponent(name) else { return nil }
                components.append(name)
            }
            return SandboxFilePath(root: root, components: components)
        }

        private nonisolated static func probeSymlink(atPath path: String) -> SymlinkProbe {
            var st = FileDialogStat()
            if lstat(path, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path),
                          !target.isEmpty else {
                        return .error
                    }
                    return .symlink(target)
                }
                return .notSymlink
            }
            if errno == ENOENT {
                return .missing
            }
            return .error
        }

        private nonisolated static func isStrictlyInside(_ path: [String], root: [String]) -> Bool {
            guard path.count > root.count else { return false }
            for i in 0..<root.count where path[i] != root[i] {
                return false
            }
            return true
        }

        private nonisolated static func isInsideOrAncestor(_ path: [String], root: [String]) -> Bool {
            let shared = min(path.count, root.count)
            for i in 0..<shared where path[i] != root[i] {
                return false
            }
            return true
        }

        private nonisolated static func resolveComponents(
            startingAt base: [String],
            appending pending: [String],
            confinedTo rootComponents: [String]?,
            hops: inout Int
        ) -> [String]? {
            var current = base
            var queue = Array(pending.reversed())
            while let segment = queue.popLast() {
                if segment.isEmpty || segment == "." {
                    continue
                }
                if segment == ".." {
                    if !current.isEmpty {
                        current.removeLast()
                    }
                    continue
                }
                current.append(segment)
                let path = "/" + current.joined(separator: "/")
                switch probeSymlink(atPath: path) {
                case .symlink(let target):
                    hops += 1
                    guard hops <= maxSymlinkHops else { return nil }
                    current.removeLast()
                    if target.hasPrefix("/") {
                        current.removeAll(keepingCapacity: true)
                    }
                    let targetSegments = target
                        .split(separator: "/", omittingEmptySubsequences: true)
                        .map(String.init)
                    for seg in targetSegments.reversed() {
                        queue.append(seg)
                    }
                case .notSymlink, .missing:
                    if let rootComponents, !isInsideOrAncestor(current, root: rootComponents) {
                        return nil
                    }
                case .error:
                    return nil
                }
            }
            return current
        }

        /// Resolves this sandbox path to a canonical `URL` inside `root` (or
        /// `baseDirectoryOverride` in tests), returning `nil` if the lexical
        /// path, a dangling symlink, a symlink loop, or any resolved symlink
        /// escapes the root directory (including resolving to root itself).
        nonisolated func resolveURL(baseDirectoryOverride: URL? = nil) -> URL? {
            guard !components.isEmpty else { return nil }
            let rawRootURL = (baseDirectoryOverride ?? root.url).standardizedFileURL
            let rawRootSegments = rawRootURL.path
                .split(separator: "/", omittingEmptySubsequences: true)
                .map(String.init)
            var rootHops = 0
            guard let rootComponents = Self.resolveComponents(
                startingAt: [],
                appending: rawRootSegments,
                confinedTo: nil,
                hops: &rootHops
            ), !rootComponents.isEmpty else {
                return nil
            }

            var current = rootComponents
            var hops = 0
            for component in components {
                guard FileDialogModifiers.isSafePathComponent(component) else { return nil }
                guard let resolved = Self.resolveComponents(
                    startingAt: current,
                    appending: [component],
                    confinedTo: rootComponents,
                    hops: &hops
                ), Self.isStrictlyInside(resolved, root: rootComponents) else {
                    return nil
                }
                current = resolved
            }

            return URL(fileURLWithPath: "/" + current.joined(separator: "/"), isDirectory: false)
        }
    }
}

#if canImport(Darwin)
private typealias FileDialogStat = Darwin.stat
#elseif canImport(Glibc)
private typealias FileDialogStat = Glibc.stat
#endif
