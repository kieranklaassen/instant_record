import CryptoKit
import Foundation
import os

extension LocalPages {
    // MARK: what a page links beside

    func isAsset(_ path: String) -> Bool {
        path.hasPrefix("/assets/") || path.hasPrefix("/vite/") || ["css", "js", "png", "jpg", "jpeg", "svg", "webp", "gif", "ico", "woff", "woff2"].contains((path as NSString).pathExtension.lowercased())
    }

    // A release is a site: its files, and for a page the shell that draws it.
    func answer(_ url: URL, from release: (folder: URL, list: Releases.List), head: Bool = false) async -> Answer {
        guard !Task.isCancelled else { return Answer(url: url, status: 404, headers: [:], body: Data()) }
        if let file = bundledFile(url.path, in: release.folder) { return file.answer(for: url, head: head) }
        // A page of the one before, still on show, asks for its own.
        if let file = bundledFile(url.path, in: before) ?? bundledFile(url.path, in: bundled) { return file.answer(for: url, head: head) }
        if isAsset(url.path) { return await asset(url, head: head) }
        guard has(url), let shell = bundledFile("/index.html", in: release.folder)?.data else { return away(to: Self.remote(url, server: server), at: url, head: head) }
        return Answer(
            url: url,
            status: 200,
            headers: ["Content-Type": "text/html; charset=utf-8", "Content-Length": String(shell.count), "Cache-Control": "no-store"],
            body: head ? Data() : shell
        )
    }

    private enum ConfinedFileRead {
        case file(Data)
        case missing
        case rejected
    }

    private static func readConfinedFile(at candidate: URL, inside rootPath: String) -> ConfinedFileRead {
        guard candidate.path.hasPrefix(rootPath) else { return .rejected }
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path.hasPrefix(rootPath) else { return .rejected }
        let fd = open(resolved.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            return (errno == ENOENT || errno == ENOTDIR) ? .missing : .rejected
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return .rejected }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? (handle.readToEnd() ?? Data()) else { return .rejected }
        return .file(data)
    }

    func bundledFile(_ path: String, in bundled: URL?) -> File? {
        guard let bundled, path.count > 1, path.hasPrefix("/"), !path.hasSuffix("/"), !path.contains("\0"),
              !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return nil }
        let root = bundled.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let relative = String(path.dropFirst())
        let candidate = root.appending(path: relative).standardizedFileURL
        switch Self.readConfinedFile(at: candidate, inside: rootPath) {
        case .file(let data):
            return File(data: data, type: File.type(path))
        case .rejected:
            return nil
        case .missing:
            break
        }
        // A page names base-1a2b3c4d5e.css, and the build keeps base.css.
        let plainRelative = relative.replacingOccurrences(of: #"(?<=[^/])-[0-9a-f]{8,64}(\.\w+)$"#, with: "$1", options: .regularExpression)
        guard plainRelative != relative,
              !plainRelative.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return nil }
        let plain = root.appending(path: plainRelative).standardizedFileURL
        guard case .file(let data) = Self.readConfinedFile(at: plain, inside: rootPath) else { return nil }
        return File(data: data, type: File.type(path))
    }

    func asset(_ url: URL, head: Bool = false) async -> Answer {
        let missing = Answer(url: url, status: 404, headers: [:], body: Data())
        guard !Task.isCancelled else { return missing }
        guard let encodedPath = URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: true)?.percentEncodedPath,
              Origin.hasSafePathSegments(encodedPath[...]),
              !Self.targetsMount(encodedPath, mount: mount) else {
            return missing
        }
        let localEpoch = cacheEpoch
        let diskEpoch = assetCache.currentEpoch
        let remote = Self.remote(url, server: server)
        let fingerprinted = url.path.range(of: #"-[0-9a-f]{8,}\.\w+$"#, options: .regularExpression) != nil
        if fingerprinted {
            if let data = await assetCache.read(for: remote, epoch: diskEpoch) {
                guard !Task.isCancelled, localEpoch == cacheEpoch, diskEpoch == assetCache.currentEpoch else { return missing }
                return File(data: data, type: File.type(url.path)).answer(for: url, head: head)
            }
            guard !Task.isCancelled, localEpoch == cacheEpoch, diskEpoch == assetCache.currentEpoch else { return missing }
        }
        var request = URLRequest(url: remote)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        prepare(&request)
        let redirect = SameOriginRedirect(server: server, mount: mount)
        let fetched = try? await session.data(for: request, delegate: redirect)
        guard !Task.isCancelled, localEpoch == cacheEpoch, diskEpoch == assetCache.currentEpoch else { return missing }
        if let (data, response) = fetched, let http = response as? HTTPURLResponse {
            if http.statusCode == 200 {
                await assetCache.write(data, for: remote, epoch: diskEpoch)
                guard !Task.isCancelled, localEpoch == cacheEpoch, diskEpoch == assetCache.currentEpoch else { return missing }
                return File(data: data, type: File.type(url.path)).answer(for: url, head: head)
            }
            if [401, 403, 404].contains(http.statusCode) || (300..<400).contains(http.statusCode) {
                await assetCache.remove(for: remote, epoch: diskEpoch)
                guard !Task.isCancelled, localEpoch == cacheEpoch, diskEpoch == assetCache.currentEpoch else { return missing }
                let status = (300..<400).contains(http.statusCode) ? 403 : http.statusCode
                return Answer(url: url, status: status, headers: [:], body: Data())
            }
        }
        if let data = await assetCache.read(for: remote, epoch: diskEpoch) {
            guard !Task.isCancelled, localEpoch == cacheEpoch, diskEpoch == assetCache.currentEpoch else { return missing }
            return File(data: data, type: File.type(url.path)).answer(for: url, head: head)
        }
        return missing
    }

    struct File {
        let data: Data
        let type: String

        func answer(for url: URL, head: Bool = false) -> Answer {
            Answer(
                url: url,
                status: 200,
                headers: ["Content-Type": type, "Content-Length": String(data.count), "Access-Control-Allow-Origin": "instant-record://app"],
                body: head ? Data() : data
            )
        }

        static func type(_ path: String) -> String {
            switch (path as NSString).pathExtension.lowercased() {
            case "css": "text/css; charset=utf-8"
            case "js", "mjs": "text/javascript; charset=utf-8"
            case "json": "application/json"
            case "svg": "image/svg+xml"
            case "png": "image/png"
            case "jpg", "jpeg": "image/jpeg"
            case "webp": "image/webp"
            case "gif": "image/gif"
            case "wasm": "application/wasm"
            case "html": "text/html; charset=utf-8"
            case "woff": "font/woff"
            case "woff2": "font/woff2"
            default: "application/octet-stream"
            }
        }
    }
}

/// Serializes asset cache disk reads, writes, deletes, and epoch resets off
/// `@MainActor` per canonical cache directory so `forget()` clears synchronously
/// and fences every `LocalPages` instance (including background trials) targeting
/// the same directory.
final class AssetDiskCache: Sendable {
    private struct WeakCache: Sendable {
        weak var value: AssetDiskCache?
    }

    private static let registry = OSAllocatedUnfairLock(initialState: [String: WeakCache]())

    private let copies: URL
    private let queue = DispatchQueue(label: "instant-record.local-pages.asset-cache", qos: .userInitiated)
    private let epoch = OSAllocatedUnfairLock(initialState: 0)
    #if DEBUG
    struct TestHooks: Sendable {
        var onReadEnqueued: (@Sendable () -> Void)?
        var onResetEpochBumped: (@Sendable () -> Void)?
    }

    private let testHooks = OSAllocatedUnfairLock(initialState: TestHooks())

    func setTestHooks(_ hooks: TestHooks) {
        testHooks.withLock { $0 = hooks }
    }
    #endif

    private init(copies: URL) {
        self.copies = copies
    }

    static func shared(for copies: URL) -> AssetDiskCache {
        let canonical = canonicalDirectory(for: copies)
        let key = canonical.path
        return registry.withLock { table in
            if let existing = table[key]?.value {
                return existing
            }
            if table.count >= 32 {
                table = table.filter { $0.value.value != nil }
            }
            let created = AssetDiskCache(copies: canonical)
            table[key] = WeakCache(value: created)
            return created
        }
    }

    private static func canonicalDirectory(for url: URL) -> URL {
        let standardized = url.standardizedFileURL
        var tail: [String] = []
        var probe = standardized
        while !FileManager.default.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            tail.append(probe.lastPathComponent)
            probe = parent
        }
        var resolved = probe.resolvingSymlinksInPath().standardizedFileURL
        for component in tail.reversed() {
            resolved.appendPathComponent(component, isDirectory: true)
        }
        var path = resolved.path(percentEncoded: false)
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    var currentEpoch: Int {
        epoch.withLock { $0 }
    }

    func fileURL(for remote: URL) -> URL {
        let digest = SHA256.hash(data: Data(remote.absoluteString.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return copies.appending(path: digest)
    }

    private func isCurrent(_ expected: Int) -> Bool {
        epoch.withLock { $0 == expected }
    }

    func perform<T: Sendable>(
        epoch expected: Int,
        fallback: T,
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        await perform(epoch: expected, fallback: fallback, notifyReadEnqueued: false, work)
    }

    private func perform<T: Sendable>(
        epoch expected: Int,
        fallback: T,
        notifyReadEnqueued: Bool,
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        guard !Task.isCancelled, isCurrent(expected) else { return fallback }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    guard !cancelled.withLock({ $0 }), self.isCurrent(expected) else {
                        continuation.resume(returning: fallback)
                        return
                    }
                    continuation.resume(returning: work())
                }
                #if DEBUG
                if notifyReadEnqueued {
                    let onReadEnqueued = testHooks.withLock { $0.onReadEnqueued }
                    onReadEnqueued?()
                }
                #endif
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    func read(for remote: URL, epoch: Int) async -> Data? {
        let url = fileURL(for: remote)
        return await perform(epoch: epoch, fallback: nil, notifyReadEnqueued: true) {
            try? Data(contentsOf: url)
        }
    }

    func write(_ data: Data, for remote: URL, epoch: Int) async {
        let copies = self.copies
        let url = fileURL(for: remote)
        await perform(epoch: epoch, fallback: ()) {
            try? FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    func remove(for remote: URL, epoch: Int) async {
        let url = fileURL(for: remote)
        await perform(epoch: epoch, fallback: ()) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func reset() {
        epoch.withLock { $0 &+= 1 }
        #if DEBUG
        let onResetEpochBumped = testHooks.withLock { $0.onResetEpochBumped }
        onResetEpochBumped?()
        #endif
        queue.sync {
            try? FileManager.default.removeItem(at: copies)
        }
    }
}
