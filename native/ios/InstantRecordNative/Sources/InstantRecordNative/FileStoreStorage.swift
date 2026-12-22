import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

extension FileStore {
    private static let metaFileName = "meta.json"
    private static let contentFileName = "content"
    private static let partialFileName = "partial"

    struct StoredMeta: Codable, Sendable {
        var type: String
        var id: String
        var name: String
        var contentType: String
        var size: Int64
        var piece: Int
        var received: Int64
        var upload: String?
        var complete: Bool
        var uploaded: Bool
        var pinned: Bool
        var failed: String?
        var addedAt: TimeInterval
        var usedAt: TimeInterval

        /// An `attach` that never finished.
        var torn: Bool { !complete && !uploaded }

        var awaitingUpload: Bool { complete && !uploaded && failed == nil }

        func isSameRecord(as other: StoredMeta) -> Bool {
            type == other.type && id == other.id
        }

        func isEvictable(keeping keep: StoredMeta?) -> Bool {
            (torn || (uploaded && !pinned)) && keep.map(isSameRecord) != true
        }

        func shown() -> FileMetadata {
            FileMetadata(
                type: type,
                id: id,
                name: name,
                contentType: contentType,
                size: size,
                local: complete,
                uploaded: uploaded,
                pinned: pinned,
                failed: failed,
                addedAt: Date(timeIntervalSince1970: addedAt),
                usedAt: Date(timeIntervalSince1970: usedAt)
            )
        }
    }

    func removeAll(where isGone: (String, String) -> Bool) async -> Int {
        cancelDownloads(where: isGone)
        cancelUploads(where: isGone)

        let gone = allMetas(includeTorn: true).filter { isGone($0.type, $0.id) }
        var removed = 0
        var droppedNow: [StoredMeta] = []
        var lockedMetas: [StoredMeta] = []

        for meta in gone {
            guard let key = Self.recordKey(meta.type, meta.id) else { continue }
            guard tryLockRecord(key) else {
                lockedMetas.append(meta)
                continue
            }
            let dropped: StoredMeta?
            if let current = readMeta(type: meta.type, id: meta.id, includeTorn: true),
               isGone(current.type, current.id) {
                dropRecord(type: meta.type, id: meta.id)
                dropped = current
            } else {
                dropped = nil
            }
            unlockRecord(key)
            if let dropped {
                removed += 1
                if !dropped.torn {
                    droppedNow.append(dropped)
                }
            }
        }
        for dropped in droppedNow {
            emit(.removed(type: dropped.type, id: dropped.id))
        }

        for meta in lockedMetas {
            guard let key = Self.recordKey(meta.type, meta.id) else { continue }
            let dropped: StoredMeta? = await withRecordLock(key) {
                if let active = downloads[key], isGone(active.type, active.id) {
                    invalidateDownload(key: key, active: active)
                }
                if let active = activeUpload, active.key == key, isGone(active.type, active.id) {
                    invalidateUpload(active)
                }
                guard let current = readMeta(type: meta.type, id: meta.id, includeTorn: true),
                      isGone(current.type, current.id) else {
                    return nil
                }
                dropRecord(type: meta.type, id: meta.id)
                return current
            }
            guard let dropped else { continue }
            removed += 1
            if !dropped.torn {
                emit(.removed(type: dropped.type, id: dropped.id))
            }
        }
        return removed
    }

    // MARK: - Room & LRU Eviction

    static func saturatingAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        if overflow {
            return rhs >= 0 ? .max : .min
        }
        return sum
    }

    private func totalSize(excluding keep: StoredMeta, adding keepSize: Int64) -> (total: Int64, overflowed: Bool) {
        var total = keepSize
        var overflowed = false
        for meta in allMetas(includeTorn: true) where !meta.isSameRecord(as: keep) {
            let (next, didOverflow) = total.addingReportingOverflow(max(0, meta.size))
            if didOverflow {
                overflowed = true
                total = .max
            } else {
                total = next
            }
        }
        return (total, overflowed)
    }

    func ensureRoom(for keep: StoredMeta, bytesToWrite: Int64) throws {
        guard bytesToWrite > 0, let budget else { return }
        let limit = max(0, budget)
        let keepSize = max(0, keep.size)
        guard keepSize <= limit else {
            throw FileStoreError.noRoom(needed: bytesToWrite)
        }

        while true {
            let (total, overflowed) = totalSize(excluding: keep, adding: keepSize)
            if !overflowed {
                let over = total - limit
                guard over > 0 else { return }
                let freed = evict(bytes: over, keeping: keep)
                if freed < over {
                    throw FileStoreError.noRoom(needed: bytesToWrite)
                }
                return
            }
            let freed = evict(bytes: .max, keeping: keep)
            if freed == 0 {
                throw FileStoreError.noRoom(needed: bytesToWrite)
            }
        }
    }

    func evict(bytes: Int64, keeping keep: StoredMeta?) -> Int64 {
        guard bytes > 0 else { return 0 }
        let droppable = allMetas(includeTorn: true)
            .filter { $0.isEvictable(keeping: keep) }
            .sorted { lhs, rhs in
                if lhs.torn != rhs.torn {
                    return lhs.torn && !rhs.torn
                }
                if lhs.complete != rhs.complete {
                    return !lhs.complete && rhs.complete
                }
                return lhs.usedAt < rhs.usedAt
            }

        var freed: Int64 = 0
        for meta in droppable {
            if freed >= bytes { break }
            guard let key = Self.recordKey(meta.type, meta.id) else { continue }
            if isDownloading(key) { continue }
            guard tryLockRecord(key) else { continue }
            let dropped: StoredMeta?
            if let current = readMeta(type: meta.type, id: meta.id, includeTorn: true),
               current.isEvictable(keeping: keep),
               dropRecord(type: meta.type, id: meta.id) {
                dropped = current
            } else {
                dropped = nil
            }
            unlockRecord(key)
            guard let dropped else { continue }
            freed = Self.saturatingAdd(freed, max(0, dropped.size))
            // Torn records were never added or visible to callers, so match
            // `tidy()` and reclaim their budget silently without `.evicted`.
            if !dropped.torn {
                emit(.evicted(type: dropped.type, id: dropped.id))
            }
        }
        return freed
    }

    // MARK: - Record Metadata & Disk Layout

    /// Whether the file here is still the one `meta` was read from.
    func isCurrent(_ meta: StoredMeta) -> Bool {
        readMeta(type: meta.type, id: meta.id)?.upload == meta.upload
    }

    /// Given an `upload`, only the file of that upload is changed.
    func mark(
        type: String,
        id: String,
        upload: String? = nil,
        attemptToken: UUID? = nil,
        mutate: (inout StoredMeta) -> Void
    ) async throws -> Bool {
        guard let key = Self.recordKey(type, id),
              let folder = recordFolderURL(type: type, id: id) else {
            return false
        }
        return try await withRecordLock(key) {
            if let attemptToken, !isUploadActive(token: attemptToken) {
                return false
            }
            guard var meta = readMeta(in: folder, includeTorn: false),
                  upload == nil || meta.upload == upload else { return false }
            mutate(&meta)
            try writeMeta(meta, in: folder)
            return true
        }
    }

    func waitingMetas() -> [StoredMeta] {
        allMetas()
            .filter(\.awaitingUpload)
            .sorted { $0.addedAt < $1.addedAt }
    }

    func waitingUploadCount() -> Int {
        allMetas().reduce(into: 0) { count, meta in
            if meta.awaitingUpload {
                count += 1
            }
        }
    }

    func hasWaitingRecord(type: String, id: String) -> Bool {
        readMeta(type: type, id: id)?.awaitingUpload == true
    }

    func recordFolderURL(type: String, id: String) -> URL? {
        guard let safeType = Self.safe(type), let safeID = Self.safe(id) else {
            return nil
        }
        return root
            .appendingPathComponent("type-\(safeType)", isDirectory: true)
            .appendingPathComponent(safeID, isDirectory: true)
    }

    func createRecordFolder(type: String, id: String) throws -> URL {
        guard let folder = recordFolderURL(type: type, id: id) else {
            throw FileStoreError.invalidRecord(type: type, id: id)
        }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func contentURL(in folder: URL) -> URL {
        folder.appendingPathComponent(Self.contentFileName)
    }

    func partialURL(in folder: URL) -> URL {
        folder.appendingPathComponent(Self.partialFileName)
    }

    /// Makes the finished partial the record's content atomically.
    func keepPartial(_ partialURL: URL, in folder: URL) throws -> URL {
        let contentURL = contentURL(in: folder)
        let errorCode: Int32 = partialURL.withUnsafeFileSystemRepresentation { source in
            contentURL.withUnsafeFileSystemRepresentation { destination in
                guard let source, let destination else { return EINVAL }
                return rename(source, destination) == 0 ? 0 : errno
            }
        }
        guard errorCode == 0 else {
            throw Self.posixError(errorCode)
        }
        return contentURL
    }

    func writeMeta(_ meta: StoredMeta, in folder: URL) throws {
        let data = try JSONEncoder().encode(meta)
        try data.write(to: folder.appendingPathComponent(Self.metaFileName), options: .atomic)
    }

    func readMeta(type: String, id: String, includeTorn: Bool = false) -> StoredMeta? {
        guard let folder = recordFolderURL(type: type, id: id) else { return nil }
        return readMeta(in: folder, includeTorn: includeTorn)
    }

    func readMeta(in folder: URL, includeTorn: Bool) -> StoredMeta? {
        let metaURL = folder.appendingPathComponent(Self.metaFileName)
        guard let data = try? Data(contentsOf: metaURL),
              let meta = try? JSONDecoder().decode(StoredMeta.self, from: data),
              Self.hasValidKey(type: meta.type, id: meta.id) else {
            return nil
        }
        return (includeTorn || !meta.torn) ? meta : nil
    }

    func allMetas(includeTorn: Bool = false) -> [StoredMeta] {
        visibleContents(of: root)
            .filter { $0.lastPathComponent.hasPrefix("type-") && $0.lastPathComponent.count > "type-".count }
            .flatMap(visibleContents)
            .compactMap { readMeta(in: $0, includeTorn: includeTorn) }
    }

    private func visibleContents(of folder: URL) -> [URL] {
        let contents = try? fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        return contents ?? []
    }

    @discardableResult
    func dropRecord(type: String, id: String) -> Bool {
        guard let folder = recordFolderURL(type: type, id: id) else { return false }
        do {
            try fileManager.removeItem(at: folder)
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return true
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return true
        } catch {
            return !fileManager.fileExists(atPath: folder.path)
        }
    }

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

    // MARK: - Encoding & Validation

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")

    static func hasValidKey(type: String, id: String) -> Bool {
        safe(type) != nil && safe(id) != nil
    }

    static func requireValidKey(type: String, id: String) throws {
        guard hasValidKey(type: type, id: id) else {
            throw FileStoreError.invalidRecord(type: type, id: id)
        }
    }

    internal static func recordKey(_ type: String, _ id: String) -> String? {
        guard let safeType = safe(type), let safeID = safe(id) else {
            return nil
        }
        return "\(safeType)/\(safeID)"
    }

    static func urlSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    static func safe(_ value: String) -> String? {
        guard !value.isEmpty else { return nil }
        let encoded = urlSegment(value)
        guard !encoded.isEmpty else { return nil }
        return encoded.hasPrefix(".") ? "%2E" + encoded.dropFirst() : encoded
    }

    static func uploadToken() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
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
