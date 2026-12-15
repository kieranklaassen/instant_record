import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// Transferable export document, symlink-confined sandbox path resolution,
/// security-scoped file reading, and action payloads for `FileDialogModifiers`.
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
            var st = stat()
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

    // MARK: - Safe Security-Scoped File Reading & Payloads

    nonisolated static let cancelledImportPayload: [String: String] = [
        "status": "cancelled",
        "count": "0",
        "files": "[]",
    ]

    nonisolated static let cancelledURLActionPayload: [String: String] = [
        "status": "cancelled",
    ]

    nonisolated static func importErrorPayload(_ error: any Error) -> [String: String] {
        [
            "status": "error",
            "error": error.localizedDescription,
            "count": "0",
            "files": "[]",
        ]
    }

    nonisolated static func urlActionResultPayload(_ result: Result<URL, any Error>) -> [String: String] {
        switch result {
        case .success(let url):
            [
                "status": "ok",
                "filename": url.lastPathComponent,
            ]
        case .failure(let error):
            [
                "status": "error",
                "error": error.localizedDescription,
            ]
        }
    }

    private struct ImportedFileRecord {
        let entry: [String: Any]
        let name: String
        let contentType: String
        let size: Int
        let text: String?
        let error: String?
    }

    /// Reads safe metadata and bounded inline UTF-8 text from imported URLs
    /// using balanced `startAccessingSecurityScopedResource` /
    /// `stopAccessingSecurityScopedResource` calls. Never throws or traps.
    /// Aborts early between URLs when `Task.isCancelled` becomes true.
    nonisolated static func readImportedURLs(
        _ urls: [URL],
        maxInlineTextBytes: Int = FileDialogModifiers.maxInlineTextBytes
    ) -> [String: String] {
        readImportedURLsIfActive(
            urls,
            maxInlineTextBytes: maxInlineTextBytes
        ) ?? cancelledImportPayload
    }

    /// Cancellable variant of `readImportedURLs` that checks cancellation
    /// before starting, between URLs, and before assembling the payload,
    /// returning `nil` if cancelled.
    nonisolated static func readImportedURLsIfActive(
        _ urls: [URL],
        maxInlineTextBytes: Int = FileDialogModifiers.maxInlineTextBytes,
        isCancelled: () -> Bool = { Task.isCancelled },
        onBeforeReadURL: ((URL) -> Void)? = nil
    ) -> [String: String]? {
        guard !isCancelled(), !Task.isCancelled else { return nil }
        var jsonEntries: [[String: Any]] = []
        jsonEntries.reserveCapacity(urls.count)
        var first: ImportedFileRecord?

        for url in urls {
            guard !isCancelled(), !Task.isCancelled else { return nil }
            onBeforeReadURL?(url)
            guard !isCancelled(), !Task.isCancelled else { return nil }
            let record = readImportedURL(url, maxInlineTextBytes: maxInlineTextBytes)
            if first == nil {
                first = record
            }
            jsonEntries.append(record.entry)
        }

        guard !isCancelled(), !Task.isCancelled else { return nil }

        var payload: [String: String] = [
            "status": "ok",
            "count": String(urls.count),
            "files": encodeJSONArray(jsonEntries),
        ]
        if let first {
            payload["name"] = first.name
            payload["content_type"] = first.contentType
            payload["size"] = String(first.size)
            if let text = first.text { payload["text"] = text }
            if let error = first.error { payload["error"] = error }
        }
        return payload
    }

    private nonisolated static func readImportedURL(
        _ url: URL,
        maxInlineTextBytes: Int
    ) -> ImportedFileRecord {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let name = url.lastPathComponent
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey, .isDirectoryKey])
        let isDirectory = values?.isDirectory ?? url.hasDirectoryPath
        let resolvedType = values?.contentType
            ?? (isDirectory ? .folder : UTType(filenameExtension: url.pathExtension))
        let contentTypeID = resolvedType?.identifier ?? ""

        var fileSize = values?.fileSize ?? 0
        if !isDirectory, values?.fileSize == nil,
           let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let number = attrs[.size] as? NSNumber {
            fileSize = number.intValue
        }

        let clampedSize = max(0, fileSize)
        var entry: [String: Any] = [
            "name": name,
            "content_type": contentTypeID,
            "size": clampedSize,
            "is_directory": isDirectory,
        ]

        var inlineText: String?
        var readError: String?

        if !isDirectory, isTextReadable(resolvedType) {
            let limit = max(0, maxInlineTextBytes)
            if fileSize > limit {
                entry["truncated"] = true
            } else {
                do {
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let chunk = try handle.read(upToCount: limit + 1) ?? Data()
                    if chunk.count > limit {
                        entry["truncated"] = true
                    } else if let decoded = String(data: chunk, encoding: .utf8) {
                        inlineText = decoded
                        entry["text"] = decoded
                        entry["truncated"] = false
                    }
                } catch {
                    readError = error.localizedDescription
                    entry["error"] = error.localizedDescription
                }
            }
        }

        return ImportedFileRecord(
            entry: entry,
            name: name,
            contentType: contentTypeID,
            size: clampedSize,
            text: inlineText,
            error: readError
        )
    }

    private nonisolated static func isTextReadable(_ type: UTType?) -> Bool {
        guard let type else { return false }
        return type.conforms(to: .text) || type.conforms(to: .json) || type.conforms(to: .xml)
    }

    private nonisolated static func encodeJSONArray(_ entries: [[String: Any]]) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: entries,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ),
        let encoded = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return encoded
    }
}
