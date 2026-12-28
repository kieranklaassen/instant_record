import Foundation
import UniformTypeIdentifiers
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Security-scoped POSIX file reading and action payloads for
/// `FileDialogModifiers`.
extension FileDialogModifiers {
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
            guard let record = readImportedURL(
                url,
                maxInlineTextBytes: maxInlineTextBytes,
                isCancelled: isCancelled
            ) else {
                return nil
            }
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

    private enum ImportedPathTarget {
        case directory
        case regularFile(size: Int)
        case nonRegular
        case statFailed(Int32)
    }

    private enum BoundedReadResult {
        case data(Data, size: Int)
        case truncated(size: Int)
        case becameDirectory
        case becameNonRegular
        case cancelled
        case failure(Error)
    }

    private nonisolated static func posixError(_ code: Int32) -> Error {
        if let posixCode = POSIXErrorCode(rawValue: code) {
            return POSIXError(posixCode)
        }
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }

    private nonisolated static func inspectTarget(at url: URL) -> ImportedPathTarget {
        var info = FileDialogStat()
        let errorCode: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return EINVAL }
            return fstatat(AT_FDCWD, path, &info, 0) == 0 ? 0 : errno
        }
        guard errorCode == 0 else {
            return .statFailed(errorCode)
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            return .directory
        case S_IFREG:
            return .regularFile(size: Int(clamping: max(0, info.st_size)))
        default:
            return .nonRegular
        }
    }

    private nonisolated static func resolveContentType(
        for url: URL,
        values: URLResourceValues?,
        isDirectory: Bool,
        statSucceeded: Bool
    ) -> UTType? {
        let rawType = values?.contentType
        let isSymlink = values?.isSymbolicLink == true || rawType == .symbolicLink
        let resolvedTargetType: UTType?
        if isSymlink {
            if statSucceeded {
                let candidate = (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.contentTypeKey]))?.contentType
                resolvedTargetType = candidate == .symbolicLink ? nil : candidate
            } else {
                resolvedTargetType = nil
            }
        } else {
            resolvedTargetType = rawType == .symbolicLink ? nil : rawType
        }

        if isDirectory {
            return resolvedTargetType ?? .folder
        }
        if isSymlink, let resolvedTargetType, resolvedTargetType != .data, resolvedTargetType != .item {
            return resolvedTargetType
        }
        return (isSymlink ? nil : resolvedTargetType)
            ?? UTType(filenameExtension: url.pathExtension)
            ?? resolvedTargetType
    }

    private nonisolated static func readRegularFileBounded(
        at url: URL,
        limit: Int,
        isCancelled: () -> Bool
    ) -> BoundedReadResult {
        guard !isCancelled(), !Task.isCancelled else { return .cancelled }

        let openOutcome: (fd: Int32, errorCode: Int32) = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return (-1, EINVAL) }
            let fd = openImportedReadOnlyNonBlocking(path)
            return fd >= 0 ? (fd, 0) : (-1, errno)
        }
        guard openOutcome.fd >= 0 else {
            return .failure(posixError(openOutcome.errorCode))
        }
        let fd = openOutcome.fd
        defer { _ = close(fd) }

        var info = FileDialogStat()
        let fstatError: Int32 = fstat(fd, &info) == 0 ? 0 : errno
        guard fstatError == 0 else {
            return .failure(posixError(fstatError))
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            return .becameDirectory
        case S_IFREG:
            break
        default:
            return .becameNonRegular
        }

        let openedSize = Int(clamping: max(0, info.st_size))
        if openedSize > limit {
            return .truncated(size: openedSize)
        }

        clearImportedNonBlocking(fd)

        let chunkSize = min(limit, 16 * 1024 - 1) + 1
        var data = Data()
        data.reserveCapacity(min(openedSize, min(limit, 64 * 1024)))
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        while true {
            guard !isCancelled(), !Task.isCancelled else { return .cancelled }
            let remaining = limit - data.count
            let toRead = min(remaining, chunkSize - 1) + 1
            let (bytesRead, readErrno): (Int, Int32) = buffer.withUnsafeMutableBytes { rawBuffer in
                let count = read(fd, rawBuffer.baseAddress, toRead)
                return count >= 0 ? (count, 0) : (count, errno)
            }
            if bytesRead > 0 {
                if bytesRead > remaining {
                    let (observedSize, overflow) = data.count.addingReportingOverflow(bytesRead)
                    return .truncated(size: max(openedSize, overflow ? .max : observedSize))
                }
                data.append(contentsOf: buffer[..<bytesRead])
            } else if bytesRead == 0 {
                return .data(data, size: data.count)
            } else if readErrno == EINTR {
                continue
            } else {
                return .failure(posixError(readErrno))
            }
        }
    }

    private nonisolated static func readImportedURL(
        _ url: URL,
        maxInlineTextBytes: Int,
        isCancelled: () -> Bool
    ) -> ImportedFileRecord? {
        guard !isCancelled(), !Task.isCancelled else { return nil }
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let name = url.lastPathComponent
        guard url.isFileURL else {
            let isDirectory = url.hasDirectoryPath
            let resolvedType = isDirectory ? UTType.folder : UTType(filenameExtension: url.pathExtension)
            let contentTypeID = resolvedType?.identifier ?? ""
            let errorMessage = CocoaError(.fileReadUnsupportedScheme).localizedDescription
            let entry: [String: Any] = [
                "name": name,
                "content_type": contentTypeID,
                "size": 0,
                "is_directory": isDirectory,
                "error": errorMessage,
            ]
            return ImportedFileRecord(
                entry: entry,
                name: name,
                contentType: contentTypeID,
                size: 0,
                text: nil,
                error: errorMessage
            )
        }

        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isDirectoryKey, .isSymbolicLinkKey])
        let target = inspectTarget(at: url)

        let isDirectory: Bool
        var clampedSize: Int
        var readError: String?
        let statSucceeded: Bool
        let canReadRegularFile: Bool

        switch target {
        case .directory:
            isDirectory = true
            clampedSize = 0
            statSucceeded = true
            canReadRegularFile = false
        case .regularFile(let size):
            isDirectory = false
            clampedSize = size
            statSucceeded = true
            canReadRegularFile = true
        case .nonRegular:
            isDirectory = false
            clampedSize = 0
            statSucceeded = true
            canReadRegularFile = false
            readError = POSIXError(.EINVAL).localizedDescription
        case .statFailed(let code):
            isDirectory = values?.isDirectory ?? url.hasDirectoryPath
            clampedSize = 0
            statSucceeded = false
            canReadRegularFile = false
            readError = posixError(code).localizedDescription
        }

        let resolvedType = resolveContentType(
            for: url,
            values: values,
            isDirectory: isDirectory,
            statSucceeded: statSucceeded
        )
        var contentTypeID = resolvedType?.identifier ?? ""
        var inlineText: String?

        var entry: [String: Any] = [
            "name": name,
            "content_type": contentTypeID,
            "size": clampedSize,
            "is_directory": isDirectory,
        ]
        if let readError {
            entry["error"] = readError
        }

        if canReadRegularFile, isTextReadable(resolvedType) {
            let limit = max(0, maxInlineTextBytes)
            if clampedSize > limit {
                entry["truncated"] = true
            } else {
                switch readRegularFileBounded(at: url, limit: limit, isCancelled: isCancelled) {
                case .data(let data, let size):
                    clampedSize = size
                    entry["size"] = clampedSize
                    if let decoded = String(data: data, encoding: .utf8) {
                        inlineText = decoded
                        entry["text"] = decoded
                        entry["truncated"] = false
                    }
                case .truncated(let size):
                    clampedSize = size
                    entry["size"] = clampedSize
                    entry["truncated"] = true
                case .becameDirectory:
                    clampedSize = 0
                    contentTypeID = UTType.folder.identifier
                    entry["is_directory"] = true
                    entry["size"] = 0
                    entry["content_type"] = contentTypeID
                case .becameNonRegular:
                    clampedSize = 0
                    entry["size"] = 0
                    let errorMessage = POSIXError(.EINVAL).localizedDescription
                    readError = errorMessage
                    entry["error"] = errorMessage
                case .cancelled:
                    return nil
                case .failure(let error):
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

#if canImport(Darwin)
private typealias FileDialogStat = Darwin.stat
private func openImportedReadOnlyNonBlocking(_ path: UnsafePointer<CChar>) -> Int32 {
    Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
}
private func clearImportedNonBlocking(_ fd: Int32) {
    let flags = Darwin.fcntl(fd, F_GETFL)
    if flags >= 0, (flags & O_NONBLOCK) != 0 {
        _ = Darwin.fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
    }
}
#elseif canImport(Glibc)
private typealias FileDialogStat = Glibc.stat
private func openImportedReadOnlyNonBlocking(_ path: UnsafePointer<CChar>) -> Int32 {
    Glibc.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
}
private func clearImportedNonBlocking(_ fd: Int32) {
    let flags = Glibc.fcntl(fd, F_GETFL)
    if flags >= 0, (flags & O_NONBLOCK) != 0 {
        _ = Glibc.fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
    }
}
#endif
