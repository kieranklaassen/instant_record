import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

extension FileStore {
    // MARK: - File I/O

    func fileSize(at url: URL) -> Int64 {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let number = attributes[.size] as? NSNumber else {
            return 0
        }
        return number.int64Value
    }

    static func posixError(_ code: Int32) -> Error {
        if let posixCode = POSIXErrorCode(rawValue: code) {
            return POSIXError(posixCode)
        }
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }

    static func regularFileSize(at url: URL) throws -> Int64 {
        guard url.isFileURL else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        var info = POSIXStat()
        let errorCode: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return EINVAL }
            return fstatat(AT_FDCWD, path, &info, 0) == 0 ? 0 : errno
        }
        guard errorCode == 0 else {
            throw posixError(errorCode)
        }
        try validateRegularFileMode(info.st_mode)
        return max(0, Int64(info.st_size))
    }

    static func existingRegularFileSizeNoFollow(at url: URL) throws -> Int64? {
        guard url.isFileURL else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        var info = POSIXStat()
        let errorCode: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return EINVAL }
            return lstat(path, &info) == 0 ? 0 : errno
        }
        if errorCode == ENOENT {
            return nil
        }
        guard errorCode == 0 else {
            throw posixError(errorCode)
        }
        try validateRegularFileMode(info.st_mode)
        return max(0, Int64(info.st_size))
    }

    static func createEmptyFile(at url: URL) throws {
        guard url.isFileURL else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let outcome: (fd: Int32, errorCode: Int32) = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return (-1, EINVAL) }
            let fd = openCreateTruncateNoFollow(path)
            return fd >= 0 ? (fd, 0) : (-1, errno)
        }
        guard outcome.fd >= 0 else {
            throw posixError(outcome.errorCode)
        }
        close(outcome.fd)
    }

    private static func validateRegularFileMode(_ mode: mode_t) throws {
        let fileType = mode & S_IFMT
        if fileType == S_IFDIR {
            throw POSIXError(.EISDIR)
        }
        guard fileType == S_IFREG else {
            throw POSIXError(.EINVAL)
        }
    }

    internal nonisolated func streamFileOffActor(from sourceURL: URL, to partialURL: URL) async throws -> Int64 {
        try Task.checkCancellation()
        let cancellation = StreamCancellationFlag()
        let written = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let written = try self.streamFile(
                            from: sourceURL,
                            to: partialURL,
                            isCancelled: { cancellation.isCancelled }
                        )
                        continuation.resume(returning: written)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
        if Task.isCancelled || cancellation.isCancelled {
            try? FileManager.default.removeItem(at: partialURL)
            throw CancellationError()
        }
        return written
    }

    internal nonisolated func streamFile(
        from sourceURL: URL,
        to partialURL: URL,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> Int64 {
        if isCancelled() {
            throw CancellationError()
        }
        guard sourceURL.isFileURL else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let openOutcome: (fd: Int32, errorCode: Int32) = sourceURL.withUnsafeFileSystemRepresentation { path in
            guard let path else { return (-1, EINVAL) }
            let fd = openReadOnlyNonBlocking(path)
            return fd >= 0 ? (fd, 0) : (-1, errno)
        }
        guard openOutcome.fd >= 0 else {
            throw Self.posixError(openOutcome.errorCode)
        }

        var info = POSIXStat()
        let fstatError: Int32 = fstat(openOutcome.fd, &info) == 0 ? 0 : errno
        guard fstatError == 0 else {
            close(openOutcome.fd)
            throw Self.posixError(fstatError)
        }
        do {
            try Self.validateRegularFileMode(info.st_mode)
        } catch {
            close(openOutcome.fd)
            throw error
        }

        let reader = FileHandle(fileDescriptor: openOutcome.fd, closeOnDealloc: true)
        defer { try? reader.close() }

        if isCancelled() {
            throw CancellationError()
        }

        try Self.createEmptyFile(at: partialURL)
        var succeeded = false
        defer {
            if !succeeded {
                try? FileManager.default.removeItem(at: partialURL)
            }
        }

        let written: Int64 = try {
            let writer = try FileHandle(forWritingTo: partialURL)
            defer { try? writer.close() }

            var totalWritten: Int64 = 0
            while true {
                if isCancelled() {
                    throw CancellationError()
                }
                let count = try withStreamAutoreleasePool { () throws -> Int in
                    let chunk = try reader.read(upToCount: chunkSize) ?? Data()
                    if chunk.isEmpty { return 0 }
                    try writer.write(contentsOf: chunk)
                    return chunk.count
                }
                if count == 0 { break }
                totalWritten = Self.saturatingAdd(totalWritten, Int64(count))
                #if DEBUG
                streamTestHooks.invoke(written: totalWritten)
                #endif
            }
            if isCancelled() {
                throw CancellationError()
            }
            try writer.synchronize()
            if isCancelled() {
                throw CancellationError()
            }
            return totalWritten
        }()

        succeeded = true
        return written
    }

    func readSlice(from url: URL, offset: Int64, length: Int) throws -> Data {
        guard offset >= 0, length > 0 else {
            throw FileStoreError.invalidUploadOffset(offset: offset, size: fileSize(at: url))
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        var piece = try handle.read(upToCount: length) ?? Data()
        while piece.count < length {
            guard let chunk = try handle.read(upToCount: length - piece.count), !chunk.isEmpty else {
                break
            }
            piece.append(chunk)
        }
        guard piece.count == length else {
            throw FileStoreError.unexpectedPieceSize(expected: length, actual: piece.count)
        }
        return piece
    }
}

#if canImport(Darwin)
private typealias POSIXStat = Darwin.stat
private func openReadOnlyNonBlocking(_ path: UnsafePointer<CChar>) -> Int32 {
    Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
}
private func openCreateTruncateNoFollow(_ path: UnsafePointer<CChar>) -> Int32 {
    Darwin.open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, mode_t(0o666))
}
#elseif canImport(Glibc)
private typealias POSIXStat = Glibc.stat
private func openReadOnlyNonBlocking(_ path: UnsafePointer<CChar>) -> Int32 {
    Glibc.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
}
private func openCreateTruncateNoFollow(_ path: UnsafePointer<CChar>) -> Int32 {
    Glibc.open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, mode_t(0o666))
}
#endif

@inline(__always)
private func withStreamAutoreleasePool<T>(_ body: () throws -> T) rethrows -> T {
    #if canImport(Darwin)
    try autoreleasepool(invoking: body)
    #else
    try body()
    #endif
}

private final class StreamCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.withLock { cancelled = true }
    }

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }
}
