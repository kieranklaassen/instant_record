import Darwin
import Foundation

extension WidgetSnapshots {
    static func posixPath(_ url: URL) -> String {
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

    func openFolderForWrite() -> Int32? {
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

    static func writeAtomically(_ data: Data, named name: String, in dirFD: Int32) -> Bool {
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

    func readRegularFile(named name: String, maxBytes: Int) -> Data? {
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

    static func readRegularData(fd: Int32, expectedSize: Int, maxBytes: Int) -> Data? {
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
}
