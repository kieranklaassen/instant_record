#if DEBUG
import Foundation

extension DevelopmentEngine {
    private static let replicaLock = NSLock()

    // MARK: finding it

    /// A server of this Mac's own.
    static func loopback(_ address: String) -> Bool {
        guard let parsed = Origin.validatedComponents(for: address) else { return false }
        let allowed = ["localhost", "127.0.0.1", "[::1]", "::1"]
        return allowed.contains(parsed.origin.host) && allowed.contains(parsed.encodedHost.lowercased())
    }

    static func localEngine(_ address: String) -> Bool {
        guard let parsed = Origin.validatedComponents(for: address),
              parsed.origin.scheme == "http",
              parsed.encodedHost == "127.0.0.1",
              parsed.components.percentEncodedPath.isEmpty,
              let portRange = parsed.components.rangeOfPort,
              !portRange.isEmpty,
              let port = parsed.components.port,
              (1...65535).contains(port),
              parsed.origin.port == port else { return false }
        return true
    }

    static func readLink(at path: String) -> Link? {
        guard !path.isEmpty else { return nil }
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 0,
              info.st_size <= Int64(maxLinkFileBytes) else { return nil }
        var data = Data()
        data.reserveCapacity(Int(info.st_size))
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let toRead = min(buffer.count, maxLinkFileBytes - data.count + 1)
            let n = buffer.withUnsafeMutableBytes { ptr in
                Darwin.read(fd, ptr.baseAddress, toRead)
            }
            if n > 0 {
                data.append(contentsOf: buffer[0..<n])
                if data.count > maxLinkFileBytes { return nil }
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let engine = object["url"] as? String,
              let key = object["key"] as? String,
              !key.isEmpty,
              localEngine(engine) else { return nil }
        return Link(url: engine, key: key)
    }

    private static func discoveryRequest(for server: String) -> URLRequest? {
        #if os(iOS) && !targetEnvironment(simulator)
        return nil
        #else
        guard let url = endpoint(server, "/native/dev") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = json([:])
        // A Rails that has just been started loads at its first request.
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Instant-Record-Development")
        return request
        #endif
    }

    private static func decodeDiscoveredLink(from data: Data) -> Link? {
        guard let path = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["path"] as? String else { return nil }
        return readLink(at: path)
    }

    /// The app's server says where the key is, and whoever runs a simulator
    /// can read it.
    static func find(_ server: String, session: URLSession = DevelopmentEngine.session) -> Link? {
        guard let request = discoveryRequest(for: server),
              case .answered(200, let data) = send(request, session: session) else { return nil }
        return decodeDiscoveredLink(from: data)
    }

    static func findAgain(server: String, session: URLSession = DevelopmentEngine.session) async -> Link? {
        guard !Task.isCancelled, let request = discoveryRequest(for: server) else { return nil }
        guard let (data, response) = try? await session.data(for: request),
              !Task.isCancelled,
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return decodeDiscoveredLink(from: data)
    }

    private static func readMarker(_ read: (UnsafeMutablePointer<UInt8>, Int) -> Int) -> UUID? {
        var room = [UInt8](repeating: 0, count: 64)
        let size = read(&room, room.count)
        guard size > 0 else { return nil }
        return UUID(uuidString: String(decoding: room[0..<size], as: UTF8.self))
    }

    private static func readMarker(at path: String) -> UUID? {
        readMarker { getxattr(path, marker, $0, $1, 0, 0) }
    }

    private static func readMarker(fd: Int32) -> UUID? {
        readMarker { fgetxattr(fd, marker, $0, $1, 0, 0) }
    }

    /// The name of the replica that stands for a database file. It is kept on
    /// the file itself, so that a file that is deleted takes it along. Where
    /// there is no file an empty one is made, which the library takes for a
    /// new database.
    static func replica(of database: String) -> String {
        let simulator = ProcessInfo.processInfo.environment["SIMULATOR_UDID"]
        let device = (simulator?.isEmpty == false ? simulator : nil) ?? "mac"
        return replicaLock.withLock {
            if let uuid = readMarker(at: database) {
                return "\(device)-\(uuid.uuidString)"
            }
            let parent = (database as NSString).deletingLastPathComponent
            if !parent.isEmpty {
                do {
                    try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
                } catch {
                    NSLog("[instant_record] Could not create replica directory %@: %@", parent, error.localizedDescription)
                }
            }
            let fd = Darwin.open(database, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
            guard fd >= 0 else {
                let code = errno
                NSLog("[instant_record] Could not open database for replica marker %@: %@", database, String(cString: strerror(code)))
                return "\(device)-\(UUID().uuidString)"
            }
            defer { Darwin.close(fd) }
            if let uuid = readMarker(fd: fd) {
                return "\(device)-\(uuid.uuidString)"
            }
            let name = UUID().uuidString
            let written = name.withCString { fsetxattr(fd, marker, $0, strlen($0), 0, 0) }
            if written != 0 {
                let code = errno
                NSLog("[instant_record] Could not persist replica marker on %@: %@", database, String(cString: strerror(code)))
            }
            return "\(device)-\(name)"
        }
    }

    /// The file that stands in a database's place has its name too.
    static func carry(from old: String, to new: String) {
        replicaLock.withLock {
            guard let uuid = readMarker(at: old) else { return }
            let name = uuid.uuidString
            let written = name.withCString { setxattr(new, marker, $0, strlen($0), 0, 0) }
            if written != 0 {
                let code = errno
                NSLog("[instant_record] Could not carry replica marker from %@ to %@: %@", old, new, String(cString: strerror(code)))
            }
        }
    }
}
#endif
