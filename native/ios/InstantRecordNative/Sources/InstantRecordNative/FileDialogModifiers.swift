import CoreTransferable
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Safe file dialog modifiers (`file-importer`, `file-exporter`, `file-mover`,
/// `file-dialog-url-enabled`) dispatched from `RareStyleStep`.
enum FileDialogModifiers {
    /// Maximum UTF-8 bytes read inline from an imported text file so large
    /// files never exhaust memory on the device.
    nonisolated static let maxInlineTextBytes = 256 * 1024

    enum FileContentType: String, Equatable, Hashable, Sendable, CaseIterable {
        case plainText = "plain-text"
        case utf8Text = "utf8-text"
        case json = "json"
        case csv = "csv"
        case tsv = "tsv"
        case html = "html"
        case xml = "xml"
        case pdf = "pdf"
        case image = "image"
        case png = "png"
        case jpeg = "jpeg"
        case audio = "audio"
        case movie = "movie"
        case zip = "zip"
        case folder = "folder"
        case data = "data"
        case item = "item"

        nonisolated var utType: UTType {
            switch self {
            case .plainText: .plainText
            case .utf8Text: .utf8PlainText
            case .json: .json
            case .csv: .commaSeparatedText
            case .tsv: .tabSeparatedText
            case .html: .html
            case .xml: .xml
            case .pdf: .pdf
            case .image: .image
            case .png: .png
            case .jpeg: .jpeg
            case .audio: .audio
            case .movie: .movie
            case .zip: .zip
            case .folder: .folder
            case .data: .data
            case .item: .item
            }
        }

        nonisolated var isExportable: Bool {
            switch self {
            case .plainText, .utf8Text, .json, .csv, .tsv, .html, .xml, .data:
                true
            case .pdf, .image, .png, .jpeg, .audio, .movie, .zip, .folder, .item:
                false
            }
        }

        nonisolated static func parseImport(_ raw: String) -> FileContentType? {
            FileContentType(rawValue: raw)
        }

        nonisolated static func parseExport(_ raw: String) -> FileContentType? {
            guard let parsed = FileContentType(rawValue: raw), parsed.isExportable else {
                return nil
            }
            return parsed
        }
    }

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
            guard !raw.isEmpty,
                  !FocusScopeAndClipboardModifiers.containsNewline(raw),
                  raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
                return nil
            }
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

    // MARK: - file-importer

    struct FileImporterSpec: Equatable, Sendable {
        let presented: String
        let contentTypes: [FileContentType]
        let allowsMultipleSelection: Bool
        let action: String

        nonisolated var allowedUTTypes: [UTType] {
            contentTypes.map(\.utType)
        }

        nonisolated func handle(
            result: Result<[URL], any Error>,
            maxInlineTextBytes: Int = FileDialogModifiers.maxInlineTextBytes,
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) {
            let action = self.action
            switch result {
            case .failure(let error):
                let payload = FileDialogModifiers.importErrorPayload(error)
                Task { @MainActor in
                    perform(action, payload)
                }
            case .success(let urls):
                Task.detached(priority: .userInitiated) {
                    let payload = FileDialogModifiers.readImportedURLs(urls, maxInlineTextBytes: maxInlineTextBytes)
                    await perform(action, payload)
                }
            }
        }

        nonisolated func handleCancellation(
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) {
            let action = self.action
            Task { @MainActor in
                perform(action, FileDialogModifiers.cancelledImportPayload)
            }
        }
    }

    /// Resolves the winning `file-importer` entry on a node so at most one
    /// `.fileImporter` attaches per node (last valid wins).
    struct FileImporterStylePlan: Equatable, Sendable {
        let spec: FileImporterSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> FileImporterStylePlan? {
            var resolved: FileImporterSpec?
            var anchorIndex: Int?
            for (index, entry) in list.enumerated() where entry.name == "file-importer" {
                if let parsed = fileImporterSpec(entry.value) {
                    resolved = parsed
                    anchorIndex = index
                }
            }
            guard let spec = resolved, let anchorIndex else { return nil }
            return FileImporterStylePlan(spec: spec, anchorIndex: anchorIndex)
        }
    }

    // MARK: - file-exporter

    struct FileExporterSpec: Equatable, Sendable {
        let presented: String
        let contentLocal: String
        let contentType: FileContentType
        let defaultFilename: String?
        let action: String

        nonisolated func handle(
            result: Result<URL, any Error>,
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) {
            let action = self.action
            let payload = FileDialogModifiers.urlActionResultPayload(result)
            Task { @MainActor in
                perform(action, payload)
            }
        }

        nonisolated func handleCancellation(
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) {
            let action = self.action
            Task { @MainActor in
                perform(action, FileDialogModifiers.cancelledURLActionPayload)
            }
        }
    }

    /// Resolves the winning `file-exporter` entry on a node so at most one
    /// `.fileExporter` attaches per node (last valid wins).
    struct FileExporterStylePlan: Equatable, Sendable {
        let spec: FileExporterSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> FileExporterStylePlan? {
            var resolved: FileExporterSpec?
            var anchorIndex: Int?
            for (index, entry) in list.enumerated() where entry.name == "file-exporter" {
                if let parsed = fileExporterSpec(entry.value) {
                    resolved = parsed
                    anchorIndex = index
                }
            }
            guard let spec = resolved, let anchorIndex else { return nil }
            return FileExporterStylePlan(spec: spec, anchorIndex: anchorIndex)
        }
    }

    // MARK: - file-mover

    enum FileMoverSource: Equatable, Sendable {
        case path(SandboxFilePath)
        case local(String)
    }

    struct FileMoverSpec: Equatable, Sendable {
        let presented: String
        let source: FileMoverSource
        let action: String

        nonisolated func resolveURL(localValue: String?, baseDirectoryOverride: URL? = nil) -> URL? {
            switch source {
            case .path(let path):
                path.resolveURL(baseDirectoryOverride: baseDirectoryOverride)
            case .local:
                localValue
                    .flatMap(SandboxFilePath.parse)
                    .flatMap { $0.resolveURL(baseDirectoryOverride: baseDirectoryOverride) }
            }
        }

        nonisolated func handle(
            result: Result<URL, any Error>,
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) {
            let action = self.action
            let payload = FileDialogModifiers.urlActionResultPayload(result)
            Task { @MainActor in
                perform(action, payload)
            }
        }

        nonisolated func handleCancellation(
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) {
            let action = self.action
            Task { @MainActor in
                perform(action, FileDialogModifiers.cancelledURLActionPayload)
            }
        }
    }

    /// Resolves the winning `file-mover` entry on a node so at most one
    /// `.fileMover` attaches per node (last valid wins).
    struct FileMoverStylePlan: Equatable, Sendable {
        let spec: FileMoverSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> FileMoverStylePlan? {
            var resolved: FileMoverSpec?
            var anchorIndex: Int?
            for (index, entry) in list.enumerated() where entry.name == "file-mover" {
                if let parsed = fileMoverSpec(entry.value) {
                    resolved = parsed
                    anchorIndex = index
                }
            }
            guard let spec = resolved, let anchorIndex else { return nil }
            return FileMoverStylePlan(spec: spec, anchorIndex: anchorIndex)
        }
    }

    // MARK: - file-dialog-url-enabled

    struct FileDialogURLEnabledSpec: Equatable, Sendable {
        let extensions: [String]
        let prefixes: [String]
        let contains: [String]
        let allowDirectories: Bool

        // Capture-free key paths on Sendable Foundation types (`URL`, `Bool`,
        // `String`). In Swift 5 mode with `-strict-concurrency=complete`,
        // SE-0418 (`InferSendableFromCaptures`) is disabled so key path
        // literals are not inferred as `Sendable`. `Sendable` is a `@_marker`
        // protocol with no runtime witness table, so these capture-free key
        // paths have identical layout to `any KeyPath<URL, T> & Sendable`.
        #if hasFeature(InferSendableFromCaptures)
        private nonisolated static let urlHasDirectoryPathKeyPath: any KeyPath<URL, Bool> & Sendable = \URL.hasDirectoryPath
        private nonisolated static let urlPathExtensionKeyPath: any KeyPath<URL, String> & Sendable = \URL.pathExtension
        private nonisolated static let urlLastPathComponentKeyPath: any KeyPath<URL, String> & Sendable = \URL.lastPathComponent
        #else
        private nonisolated static let urlHasDirectoryPathKeyPath = unsafeBitCast(
            \URL.hasDirectoryPath,
            to: (any KeyPath<URL, Bool> & Sendable).self
        )
        private nonisolated static let urlPathExtensionKeyPath = unsafeBitCast(
            \URL.pathExtension,
            to: (any KeyPath<URL, String> & Sendable).self
        )
        private nonisolated static let urlLastPathComponentKeyPath = unsafeBitCast(
            \URL.lastPathComponent,
            to: (any KeyPath<URL, String> & Sendable).self
        )
        #endif

        /// Builds an XPC-codable `Foundation.Predicate<URL>` using only
        /// standard Foundation predicate expressions.
        nonisolated func predicate() -> Predicate<URL> {
            let exactExtensions = FileDialogModifiers.asciiCaseVariants(for: self.extensions)
            let prefixes = self.prefixes
            let contains = self.contains
            let allowDirectories = self.allowDirectories
            let skipExt = exactExtensions.isEmpty
            let skipPrefix = prefixes.isEmpty
            let skipContains = contains.isEmpty
            let hasFileRules = !(skipExt && skipPrefix && skipContains)

            return Predicate<URL> { url in
                let urlArg = PredicateExpressions.build_Arg(url)
                let isDirectory = PredicateExpressions.build_KeyPath(
                    root: urlArg,
                    keyPath: Self.urlHasDirectoryPathKeyPath
                )
                let pathExtension = PredicateExpressions.build_KeyPath(
                    root: urlArg,
                    keyPath: Self.urlPathExtensionKeyPath
                )
                let lastPathComponent = PredicateExpressions.build_KeyPath(
                    root: urlArg,
                    keyPath: Self.urlLastPathComponentKeyPath
                )
                let matchesExt = PredicateExpressions.build_Disjunction(
                    lhs: PredicateExpressions.build_Arg(skipExt),
                    rhs: PredicateExpressions.build_contains(
                        PredicateExpressions.build_Arg(exactExtensions),
                        pathExtension
                    )
                )
                let matchesPrefix = PredicateExpressions.build_Disjunction(
                    lhs: PredicateExpressions.build_Arg(skipPrefix),
                    rhs: PredicateExpressions.build_contains(
                        PredicateExpressions.build_Arg(prefixes),
                        where: { prefix in
                            PredicateExpressions.build_starts(
                                lastPathComponent,
                                with: PredicateExpressions.build_Arg(prefix)
                            )
                        }
                    )
                )
                let matchesContains = PredicateExpressions.build_Disjunction(
                    lhs: PredicateExpressions.build_Arg(skipContains),
                    rhs: PredicateExpressions.build_contains(
                        PredicateExpressions.build_Arg(contains),
                        where: { part in
                            PredicateExpressions.build_localizedStandardContains(
                                lastPathComponent,
                                PredicateExpressions.build_Arg(part)
                            )
                        }
                    )
                )
                let matchesFileRules = PredicateExpressions.build_Conjunction(
                    lhs: PredicateExpressions.build_Conjunction(
                        lhs: PredicateExpressions.build_Conjunction(
                            lhs: PredicateExpressions.build_Arg(hasFileRules),
                            rhs: matchesExt
                        ),
                        rhs: matchesPrefix
                    ),
                    rhs: matchesContains
                )
                return PredicateExpressions.build_Conditional(
                    isDirectory,
                    PredicateExpressions.build_Arg(allowDirectories),
                    matchesFileRules
                )
            }
        }
    }

    /// Resolves the winning `file-dialog-url-enabled` entry on a node so at
    /// most one `.fileDialogURLEnabled` attaches per node (last valid wins).
    struct FileDialogURLEnabledStylePlan: Equatable, Sendable {
        let spec: FileDialogURLEnabledSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> FileDialogURLEnabledStylePlan? {
            var resolved: FileDialogURLEnabledSpec?
            var anchorIndex: Int?
            for (index, entry) in list.enumerated() where entry.name == "file-dialog-url-enabled" {
                if let parsed = fileDialogURLEnabledSpec(entry.value) {
                    resolved = parsed
                    anchorIndex = index
                }
            }
            guard let spec = resolved, let anchorIndex else { return nil }
            return FileDialogURLEnabledStylePlan(spec: spec, anchorIndex: anchorIndex)
        }
    }

    // MARK: - Parsers

    private nonisolated static func parseDollarLocal(_ raw: String) -> String? {
        guard raw.hasPrefix("$") else { return nil }
        let local = String(raw.dropFirst())
        guard !local.isEmpty, !local.contains(where: \.isWhitespace) else { return nil }
        return local
    }

    nonisolated static func isSafePathComponent(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        for scalar in name.unicodeScalars {
            let v = scalar.value
            if v < 0x20 || v == 0x7F || scalar == "/" || scalar == "\\" || scalar == ":" {
                return false
            }
        }
        return !FocusScopeAndClipboardModifiers.containsNewline(name)
    }

    private nonisolated static func isValidExtensionToken(_ token: String) -> Bool {
        guard let first = token.unicodeScalars.first, isASCIIAlphaNum(first) else { return false }
        return token.unicodeScalars.allSatisfy { scalar in
            isASCIIAlphaNum(scalar) || scalar == "_" || scalar == "-" || scalar == "+"
        }
    }

    private nonisolated static func isASCIIAlphaNum(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
    }

    /// Precomputes exact, locale-independent ASCII case variants for validated
    /// extension tokens: all `2^k` combinations when `k <= 5` ASCII letters,
    /// and `[lower, upper, capitalized]` for longer tokens.
    nonisolated static func asciiCaseVariants(for extensions: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for token in extensions {
            let lowerBytes: [UInt8] = token.utf8.map { b in
                (b >= 0x41 && b <= 0x5A) ? (b + 32) : b
            }
            var letterIndices: [Int] = []
            for (index, byte) in lowerBytes.enumerated() where byte >= 0x61 && byte <= 0x7A {
                letterIndices.append(index)
            }
            if letterIndices.count <= 5 {
                let total = 1 << letterIndices.count
                for mask in 0..<total {
                    var bytes = lowerBytes
                    for (bit, pos) in letterIndices.enumerated() where (mask & (1 << bit)) != 0 {
                        bytes[pos] -= 32
                    }
                    let variant = String(decoding: bytes, as: UTF8.self)
                    if seen.insert(variant).inserted {
                        result.append(variant)
                    }
                }
            } else {
                let lower = String(decoding: lowerBytes, as: UTF8.self)
                let upperBytes = lowerBytes.map { ($0 >= 0x61 && $0 <= 0x7A) ? ($0 - 32) : $0 }
                let upper = String(decoding: upperBytes, as: UTF8.self)
                var capBytes = lowerBytes
                if let firstLetter = letterIndices.first {
                    capBytes[firstLetter] -= 32
                }
                let capitalized = String(decoding: capBytes, as: UTF8.self)
                for variant in [lower, upper, capitalized] where seen.insert(variant).inserted {
                    result.append(variant)
                }
            }
        }
        return result
    }

    private nonisolated static func isValidFilenameFragment(_ token: String) -> Bool {
        guard !token.isEmpty else { return false }
        for scalar in token.unicodeScalars {
            let v = scalar.value
            if v < 0x20 || v == 0x7F || scalar == "/" || scalar == "\\" || scalar == ":" {
                return false
            }
        }
        return !FocusScopeAndClipboardModifiers.containsNewline(token)
    }

    /// Parses `"$<presented>; <types>; <action>"` or
    /// `"$<presented>; <types>; single|multiple; <action>"`.
    nonisolated static func fileImporterSpec(_ raw: String) -> FileImporterSpec? {
        guard !raw.isEmpty,
              !FocusScopeAndClipboardModifiers.containsNewline(raw),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
            return nil
        }
        let segments = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard segments.count == 3 || segments.count == 4 else { return nil }

        guard let presented = parseDollarLocal(segments[0].trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }

        let rawTypes = segments[1].split(separator: ",", omittingEmptySubsequences: false)
        guard !rawTypes.isEmpty else { return nil }
        var contentTypes: [FileContentType] = []
        var seenTypes: Set<FileContentType> = []
        contentTypes.reserveCapacity(rawTypes.count)
        for item in rawTypes {
            let token = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = FileContentType.parseImport(token),
                  seenTypes.insert(parsed).inserted else {
                return nil
            }
            contentTypes.append(parsed)
        }

        let allowsMultiple: Bool
        let actionRaw: Substring
        if segments.count == 4 {
            let mode = segments[2].trimmingCharacters(in: .whitespacesAndNewlines)
            switch mode {
            case "multiple": allowsMultiple = true
            case "single": allowsMultiple = false
            default: return nil
            }
            actionRaw = segments[3]
        } else {
            allowsMultiple = false
            actionRaw = segments[2]
        }

        let action = actionRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !action.isEmpty else { return nil }

        return FileImporterSpec(
            presented: presented,
            contentTypes: contentTypes,
            allowsMultipleSelection: allowsMultiple,
            action: action
        )
    }

    /// Parses `"$<presented>; $<content>; <type>; <action>"` or
    /// `"$<presented>; $<content>; <type>; <filename>; <action>"`.
    nonisolated static func fileExporterSpec(_ raw: String) -> FileExporterSpec? {
        guard !raw.isEmpty,
              !FocusScopeAndClipboardModifiers.containsNewline(raw),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
            return nil
        }
        let segments = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard segments.count == 4 || segments.count == 5 else { return nil }

        guard let presented = parseDollarLocal(segments[0].trimmingCharacters(in: .whitespacesAndNewlines)),
              let contentLocal = parseDollarLocal(segments[1].trimmingCharacters(in: .whitespacesAndNewlines)),
              let contentType = FileContentType.parseExport(segments[2].trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }

        let defaultFilename: String?
        let actionRaw: Substring
        if segments.count == 5 {
            let filename = segments[3].trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSafePathComponent(filename) else { return nil }
            defaultFilename = filename
            actionRaw = segments[4]
        } else {
            defaultFilename = nil
            actionRaw = segments[3]
        }

        let action = actionRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !action.isEmpty else { return nil }

        return FileExporterSpec(
            presented: presented,
            contentLocal: contentLocal,
            contentType: contentType,
            defaultFilename: defaultFilename,
            action: action
        )
    }

    /// Parses `"$<presented>; <sandbox-path-or-$local>; <action>"`.
    nonisolated static func fileMoverSpec(_ raw: String) -> FileMoverSpec? {
        guard !raw.isEmpty,
              !FocusScopeAndClipboardModifiers.containsNewline(raw),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
            return nil
        }
        let segments = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard segments.count == 3 else { return nil }

        guard let presented = parseDollarLocal(segments[0].trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }

        let sourceRaw = segments[1].trimmingCharacters(in: .whitespacesAndNewlines)
        let source: FileMoverSource
        if sourceRaw.hasPrefix("$") {
            guard let local = parseDollarLocal(sourceRaw) else { return nil }
            source = .local(local)
        } else {
            guard let sandboxPath = SandboxFilePath.parse(sourceRaw) else { return nil }
            source = .path(sandboxPath)
        }

        let action = segments[2].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !action.isEmpty else { return nil }

        return FileMoverSpec(presented: presented, source: source, action: action)
    }

    /// Parses semicolon-separated URL filter clauses (`ext:`, `prefix:`,
    /// `contains:`, and `directories`).
    nonisolated static func fileDialogURLEnabledSpec(_ raw: String) -> FileDialogURLEnabledSpec? {
        guard !raw.isEmpty,
              !FocusScopeAndClipboardModifiers.containsNewline(raw),
              raw.trimmingCharacters(in: .whitespacesAndNewlines) == raw else {
            return nil
        }
        let clauses = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard !clauses.isEmpty else { return nil }

        var extensions: [String] = []
        var prefixes: [String] = []
        var contains: [String] = []
        var allowDirectories = false
        var seenClauses: Set<String> = []

        for clause in clauses {
            let trimmed = clause.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }

            if trimmed == "directories" {
                guard seenClauses.insert("directories").inserted else { return nil }
                allowDirectories = true
                continue
            }

            guard let colon = trimmed.firstIndex(of: ":") else { return nil }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
            let body = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty, seenClauses.insert(key).inserted else { return nil }

            let items = body.split(separator: ",", omittingEmptySubsequences: false)
            guard !items.isEmpty else { return nil }

            switch key {
            case "ext":
                var seen: Set<String> = []
                for item in items {
                    let token = item.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard isValidExtensionToken(token) else { return nil }
                    let lowered = token.lowercased()
                    guard seen.insert(lowered).inserted else { return nil }
                    extensions.append(lowered)
                }
            case "prefix":
                var seen: Set<String> = []
                for item in items {
                    let token = item.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard isValidFilenameFragment(token), seen.insert(token).inserted else { return nil }
                    prefixes.append(token)
                }
            case "contains":
                var seen: Set<String> = []
                for item in items {
                    let token = item.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard isValidFilenameFragment(token), seen.insert(token).inserted else { return nil }
                    contains.append(token)
                }
            default:
                return nil
            }
        }

        guard allowDirectories || !extensions.isEmpty || !prefixes.isEmpty || !contains.isEmpty else {
            return nil
        }

        return FileDialogURLEnabledSpec(
            extensions: extensions,
            prefixes: prefixes,
            contains: contains,
            allowDirectories: allowDirectories
        )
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

    /// Reads safe metadata and bounded inline UTF-8 text from imported URLs
    /// using balanced `startAccessingSecurityScopedResource` /
    /// `stopAccessingSecurityScopedResource` calls. Never throws or traps.
    nonisolated static func readImportedURLs(
        _ urls: [URL],
        maxInlineTextBytes: Int = FileDialogModifiers.maxInlineTextBytes
    ) -> [String: String] {
        var jsonEntries: [[String: Any]] = []
        jsonEntries.reserveCapacity(urls.count)

        var firstName: String?
        var firstContentType: String?
        var firstSize: Int?
        var firstText: String?
        var firstError: String?

        for url in urls {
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

            var entry: [String: Any] = [
                "name": name,
                "content_type": contentTypeID,
                "size": max(0, fileSize),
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

            if firstName == nil {
                firstName = name
                firstContentType = contentTypeID
                firstSize = max(0, fileSize)
                firstText = inlineText
                firstError = readError
            }
            jsonEntries.append(entry)
        }

        var payload: [String: String] = [
            "status": "ok",
            "count": String(urls.count),
            "files": encodeJSONArray(jsonEntries),
        ]
        if let firstName { payload["name"] = firstName }
        if let firstContentType { payload["content_type"] = firstContentType }
        if let firstSize { payload["size"] = String(firstSize) }
        if let firstText { payload["text"] = firstText }
        if let firstError { payload["error"] = firstError }
        return payload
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
    @MainActor
    static func presentedBinding(local: String, route: Route, host: AppHost) -> Binding<Bool> {
        Binding<Bool>(
            get: { host.locals.of(route).box(local).value == "true" },
            set: { next in
                let desired = next ? "true" : "false"
                let liveBox = host.locals.of(route).box(local)
                if liveBox.value != desired {
                    host.write(desired, to: local, on: route, moving: false)
                }
            }
        )
    }
}

// MARK: - ViewModifiers

@MainActor
struct FileImporterStep: ViewModifier {
    let spec: FileDialogModifiers.FileImporterSpec
    let route: Route
    let host: AppHost
    let args: [String: String]

    var isPresented: Bool {
        host.locals.of(route).box(spec.presented).value == "true"
    }

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        let _ = isPresented
        let presented = FileDialogModifiers.presentedBinding(local: spec.presented, route: route, host: host)
        let spec = self.spec
        let route = self.route
        let host = self.host
        let args = self.args
        let deliver: @MainActor @Sendable (String, [String: String]) -> Void = { action, payload in
            host.perform(action, args: args, values: payload, on: route)
        }
        content.fileImporter(
            isPresented: presented,
            allowedContentTypes: spec.allowedUTTypes,
            allowsMultipleSelection: spec.allowsMultipleSelection,
            onCompletion: { result in
                spec.handle(result: result, perform: deliver)
            },
            onCancellation: {
                spec.handleCancellation(perform: deliver)
            }
        )
        #else
        content
        #endif
    }
}

@MainActor
struct FileExporterStep: ViewModifier {
    let spec: FileDialogModifiers.FileExporterSpec
    let route: Route
    let host: AppHost
    let args: [String: String]

    var isPresented: Bool {
        host.locals.of(route).box(spec.presented).value == "true"
    }

    var contentText: String {
        host.locals.of(route).box(spec.contentLocal).value
    }

    var presentedDocument: FileDialogModifiers.ExportedTextDocument? {
        isPresented
            ? FileDialogModifiers.ExportedTextDocument(text: contentText, contentType: spec.contentType)
            : nil
    }

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        let document = presentedDocument
        let presented = FileDialogModifiers.presentedBinding(local: spec.presented, route: route, host: host)
        let spec = self.spec
        let route = self.route
        let host = self.host
        let args = self.args
        let deliver: @MainActor @Sendable (String, [String: String]) -> Void = { action, payload in
            host.perform(action, args: args, values: payload, on: route)
        }
        content.fileExporter(
            isPresented: presented,
            item: document,
            contentTypes: [spec.contentType.utType],
            defaultFilename: spec.defaultFilename,
            onCompletion: { result in
                spec.handle(result: result, perform: deliver)
            },
            onCancellation: {
                spec.handleCancellation(perform: deliver)
            }
        )
        #else
        content
        #endif
    }
}

@MainActor
struct FileMoverStep: ViewModifier {
    let spec: FileDialogModifiers.FileMoverSpec
    let route: Route
    let host: AppHost
    let args: [String: String]

    var isPresented: Bool {
        host.locals.of(route).box(spec.presented).value == "true"
    }

    var resolvedFileURL: URL? {
        switch spec.source {
        case .path:
            spec.resolveURL(localValue: nil)
        case .local(let name):
            spec.resolveURL(localValue: host.locals.of(route).box(name).value)
        }
    }

    var presentedFileURL: URL? {
        isPresented ? resolvedFileURL : nil
    }

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        let fileURL = presentedFileURL
        let presented = FileDialogModifiers.presentedBinding(local: spec.presented, route: route, host: host)
        let spec = self.spec
        let route = self.route
        let host = self.host
        let args = self.args
        let deliver: @MainActor @Sendable (String, [String: String]) -> Void = { action, payload in
            host.perform(action, args: args, values: payload, on: route)
        }
        content.fileMover(
            isPresented: presented,
            file: fileURL,
            onCompletion: { result in
                spec.handle(result: result, perform: deliver)
            },
            onCancellation: {
                spec.handleCancellation(perform: deliver)
            }
        )
        #else
        content
        #endif
    }
}

@MainActor
struct FileDialogURLEnabledStep: ViewModifier {
    let spec: FileDialogModifiers.FileDialogURLEnabledSpec

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        content.fileDialogURLEnabled(spec.predicate())
        #else
        content
        #endif
    }
}
