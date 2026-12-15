import CryptoKit
import Foundation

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
        guard has(url), let shell = try? Data(contentsOf: release.folder.appending(path: "index.html")) else { return away(to: Self.remote(url, server: server), at: url, head: head) }
        return Answer(
            url: url,
            status: 200,
            headers: ["Content-Type": "text/html; charset=utf-8", "Content-Length": String(shell.count), "Cache-Control": "no-store"],
            body: head ? Data() : shell
        )
    }

    func bundledFile(_ path: String, in bundled: URL?) -> File? {
        guard let bundled, path.count > 1, !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return nil }
        let file = bundled.appending(path: String(path.dropFirst())).standardizedFileURL
        // A path with .. in it names nothing outside.
        guard file.path.hasPrefix(bundled.standardizedFileURL.path + "/") else { return nil }
        if let data = try? Data(contentsOf: file) { return File(data: data, type: File.type(path)) }
        // A page names base-1a2b3c4d5e.css, and the build keeps base.css.
        let plain = file.path.replacingOccurrences(of: #"-[0-9a-f]{8,64}(\.\w+)$"#, with: "$1", options: .regularExpression)
        guard plain != file.path, let data = FileManager.default.contents(atPath: plain) else { return nil }
        return File(data: data, type: File.type(path))
    }

    func asset(_ url: URL, head: Bool = false) async -> Answer {
        guard !Task.isCancelled else { return Answer(url: url, status: 404, headers: [:], body: Data()) }
        let remote = Self.remote(url, server: server)
        let copy = copies.appending(path: SHA256.hash(data: Data(remote.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined())
        let fingerprinted = url.path.range(of: #"-[0-9a-f]{8,}\.\w+$"#, options: .regularExpression) != nil
        if fingerprinted, let data = try? Data(contentsOf: copy) { return File(data: data, type: File.type(url.path)).answer(for: url, head: head) }
        var request = URLRequest(url: remote)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        prepare(&request)
        let redirect = SameOriginRedirect(server: server)
        let epoch = cacheEpoch
        let fetched = try? await session.data(for: request, delegate: redirect)
        guard !Task.isCancelled, epoch == cacheEpoch else { return Answer(url: url, status: 404, headers: [:], body: Data()) }
        if let (data, response) = fetched, let http = response as? HTTPURLResponse {
            if http.statusCode == 200 {
                try? FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
                try? data.write(to: copy, options: .atomic)
                return File(data: data, type: File.type(url.path)).answer(for: url, head: head)
            }
            if [401, 403, 404].contains(http.statusCode) || (300..<400).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: copy)
                let status = (300..<400).contains(http.statusCode) ? 403 : http.statusCode
                return Answer(url: url, status: status, headers: [:], body: Data())
            }
        }
        if let data = try? Data(contentsOf: copy) { return File(data: data, type: File.type(url.path)).answer(for: url, head: head) }
        return Answer(url: url, status: 404, headers: [:], body: Data())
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
