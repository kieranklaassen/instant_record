import Foundation

/// Errors thrown by `FileStore` when attaching, reading, downloading, or syncing
/// a `sync_file` record's bytes.
public enum FileStoreError: Error, Equatable, LocalizedError {
    case emptyFile
    case invalidRecord(type: String, id: String)
    case alreadyAttached(type: String, id: String)
    case invalidChunkSize(Int)
    case fileMissing(type: String, id: String)
    case noRoom(needed: Int64)
    case httpError(status: Int, message: String?)
    case unexpectedPieceSize(expected: Int, actual: Int)
    case invalidUploadOffset(offset: Int64, size: Int64)
    case uploadStalled
    case invalidURL

    public var errorDescription: String? {
        switch self {
        case .emptyFile:
            return "A file needs bytes"
        case .invalidRecord:
            return "Record type and id must not be empty or dot segments ('.' or '..')"
        case let .alreadyAttached(type, id):
            return "\(type) \(id) already has a file. A new file is a new record."
        case let .invalidChunkSize(size):
            return "chunkSize must be a positive integer, got \(size)"
        case let .fileMissing(type, id):
            return "\(type) \(id) has no file on the server"
        case let .noRoom(needed):
            return "No room to keep \(needed) bytes"
        case let .httpError(status, message):
            return message ?? "The server answered \(status)"
        case let .unexpectedPieceSize(expected, actual):
            return "A piece arrived the wrong size (expected \(expected), got \(actual))"
        case let .invalidUploadOffset(offset, size):
            return "The server returned an invalid upload offset (\(offset) for \(size) bytes)"
        case .uploadStalled:
            return "The upload is not moving"
        case .invalidURL:
            return "Could not build the file endpoint URL"
        }
    }
}

/// Summary of what is known locally about a record's file.
public struct FileMetadata: Equatable, Sendable {
    public let type: String
    public let id: String
    public let name: String
    public let contentType: String
    public let size: Int64
    public let local: Bool
    public let uploaded: Bool
    public let pinned: Bool
    public let failed: String?
    public let addedAt: Date
    public let usedAt: Date
}

/// Metadata returned when a file is attached locally, matching Active Storage's
/// blob attribute names for the form/mutation that creates the record.
public struct AttachedFile: Equatable, Sendable {
    public let filename: String
    public let contentType: String
    public let byteSize: Int64
    public let localURL: URL
}

/// Local storage accounting for `FileStore`.
public struct StorageUsage: Equatable, Sendable {
    public let files: Int
    public let bytes: Int64
    public let waiting: Int
    public let waitingBytes: Int64
}

/// Outcome of one upload sync pass.
public struct FileSyncResult: Equatable, Sendable {
    public let sent: Int
    public let waiting: Int
}

/// Byte progress during a chunked upload or download.
public struct TransferProgress: Equatable, Sendable {
    public let transferred: Int64
    public let size: Int64
}

/// Lifecycle events emitted by `FileStore`.
public enum FileEvent: Equatable, Sendable {
    case added(type: String, id: String)
    case progress(type: String, id: String, transferred: Int64, size: Int64)
    case uploaded(type: String, id: String)
    case failed(type: String, id: String, reason: String)
    case fetched(type: String, id: String)
    case evicted(type: String, id: String)
    case removed(type: String, id: String)
}

/// Minimal async HTTP interface used by `FileStore`, allowing tests to stub the
/// server without opening real sockets.
public protocol FileHTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Default `FileHTTPClient` backed by `URLSession` and an InstantRecord
/// `Transport` so authentication headers and request preparation apply to file
/// transfers too.
public final class TransportFileHTTPClient: FileHTTPClient, @unchecked Sendable {
    private let sessionBox: SessionBox
    private let transport: Transport

    var session: URLSession {
        guard let active = sessionBox.activeSession() else {
            preconditionFailure("TransportFileHTTPClient.sessionBox is never invalidated before deinit")
        }
        return active
    }

    var hasSession: Bool {
        sessionBox.hasSession
    }

    public convenience init(transport: Transport = Transport(), timeout: TimeInterval = 120) {
        self.init(
            transport: transport,
            timeout: timeout,
            sessionFactory: { configuration in
                URLSession(configuration: configuration, delegate: CredentialsStayHome(), delegateQueue: nil)
            }
        )
    }

    init(
        transport: Transport = Transport(),
        timeout: TimeInterval = 120,
        sessionFactory: @escaping @Sendable (URLSessionConfiguration) -> URLSession
    ) {
        let sanitizedTimeout = timeout.isFinite && timeout > 0 ? timeout : 120
        self.transport = transport
        self.sessionBox = SessionBox(invalidation: .finishTasks) {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = sanitizedTimeout
            configuration.waitsForConnectivity = false
            return sessionFactory(configuration)
        }
    }

    init(transport: Transport = Transport(), session: URLSession) {
        self.transport = transport
        self.sessionBox = SessionBox(session: session, invalidation: .finishTasks)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var prepared = request
        transport.prepareRequest(&prepared)
        #if DEBUG
        if Development.offline { throw URLError(.notConnectedToInternet) }
        #endif
        let (data, response) = try await session.data(for: prepared)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }
}
