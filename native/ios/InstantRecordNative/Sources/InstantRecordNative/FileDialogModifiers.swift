import Foundation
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

    // MARK: - Shared Plan & Dispatch Helpers

    nonisolated static func resolveLastValid<Spec>(
        named name: String,
        in list: [(name: String, value: String)],
        parse: (String) -> Spec?
    ) -> (spec: Spec, anchorIndex: Int)? {
        var resolved: (spec: Spec, anchorIndex: Int)?
        for (index, entry) in list.enumerated() where entry.name == name {
            if let parsed = parse(entry.value) {
                resolved = (parsed, index)
            }
        }
        return resolved
    }

    @discardableResult
    private nonisolated static func deliverOnMainActor(
        action: String,
        payload: [String: String],
        perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
    ) -> Task<Void, Never> {
        Task { @MainActor in
            guard !Task.isCancelled else { return }
            perform(action, payload)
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

        @discardableResult
        nonisolated func handle(
            result: Result<[URL], any Error>,
            maxInlineTextBytes: Int = FileDialogModifiers.maxInlineTextBytes,
            onBeforeReadURL: (@Sendable (URL) -> Void)? = nil,
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> Task<Void, Never> {
            let action = self.action
            switch result {
            case .failure(let error):
                return FileDialogModifiers.deliverOnMainActor(
                    action: action,
                    payload: FileDialogModifiers.importErrorPayload(error),
                    perform: perform
                )
            case .success(let urls):
                return Task(priority: .userInitiated) { @MainActor in
                    guard !Task.isCancelled else { return }
                    let waiter = AppHost.OneShotWaiter<[String: String]?>()
                    // Offload synchronous file I/O from Swift's limited cooperative thread pool.
                    DispatchQueue.global(qos: .userInitiated).async {
                        guard !waiter.isCancelled else { return }
                        let payload = FileDialogModifiers.readImportedURLsIfActive(
                            urls,
                            maxInlineTextBytes: maxInlineTextBytes,
                            isCancelled: { waiter.isCancelled },
                            onBeforeReadURL: onBeforeReadURL
                        )
                        waiter.resolve(payload)
                    }
                    guard let payload = await waiter.wait(cancellingWith: nil), !Task.isCancelled else {
                        return
                    }
                    perform(action, payload)
                }
            }
        }

        @discardableResult
        nonisolated func handleCancellation(
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> Task<Void, Never> {
            FileDialogModifiers.deliverOnMainActor(
                action: action,
                payload: FileDialogModifiers.cancelledImportPayload,
                perform: perform
            )
        }
    }

    /// Resolves the winning `file-importer` entry on a node so at most one
    /// `.fileImporter` attaches per node (last valid wins).
    struct FileImporterStylePlan: Equatable, Sendable {
        let spec: FileImporterSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> FileImporterStylePlan? {
            resolveLastValid(named: "file-importer", in: list, parse: fileImporterSpec)
                .map { FileImporterStylePlan(spec: $0.spec, anchorIndex: $0.anchorIndex) }
        }
    }

    // MARK: - file-exporter

    struct FileExporterSpec: Equatable, Sendable {
        let presented: String
        let contentLocal: String
        let contentType: FileContentType
        let defaultFilename: String?
        let action: String

        @discardableResult
        nonisolated func handle(
            result: Result<URL, any Error>,
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> Task<Void, Never> {
            FileDialogModifiers.deliverOnMainActor(
                action: action,
                payload: FileDialogModifiers.urlActionResultPayload(result),
                perform: perform
            )
        }

        @discardableResult
        nonisolated func handleCancellation(
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> Task<Void, Never> {
            FileDialogModifiers.deliverOnMainActor(
                action: action,
                payload: FileDialogModifiers.cancelledURLActionPayload,
                perform: perform
            )
        }
    }

    /// Resolves the winning `file-exporter` entry on a node so at most one
    /// `.fileExporter` attaches per node (last valid wins).
    struct FileExporterStylePlan: Equatable, Sendable {
        let spec: FileExporterSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> FileExporterStylePlan? {
            resolveLastValid(named: "file-exporter", in: list, parse: fileExporterSpec)
                .map { FileExporterStylePlan(spec: $0.spec, anchorIndex: $0.anchorIndex) }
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

        @discardableResult
        nonisolated func handle(
            result: Result<URL, any Error>,
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> Task<Void, Never> {
            FileDialogModifiers.deliverOnMainActor(
                action: action,
                payload: FileDialogModifiers.urlActionResultPayload(result),
                perform: perform
            )
        }

        @discardableResult
        nonisolated func handleCancellation(
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> Task<Void, Never> {
            FileDialogModifiers.deliverOnMainActor(
                action: action,
                payload: FileDialogModifiers.cancelledURLActionPayload,
                perform: perform
            )
        }
    }

    /// Resolves the winning `file-mover` entry on a node so at most one
    /// `.fileMover` attaches per node (last valid wins).
    struct FileMoverStylePlan: Equatable, Sendable {
        let spec: FileMoverSpec
        let anchorIndex: Int

        nonisolated static func resolve(from list: [(name: String, value: String)]) -> FileMoverStylePlan? {
            resolveLastValid(named: "file-mover", in: list, parse: fileMoverSpec)
                .map { FileMoverStylePlan(spec: $0.spec, anchorIndex: $0.anchorIndex) }
        }
    }
}
