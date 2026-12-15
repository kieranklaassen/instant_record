import Foundation
import SwiftUI

/// SwiftUI `ViewModifier` steps and local-state binding helpers for
/// `FileDialogModifiers`.
extension FileDialogModifiers {
    /// Lock-backed task controller that tracks the active file-dialog callback
    /// task, cancels superseded work on replacement, cancels on view disappear,
    /// and cancels on `deinit` outside any lock without touching `@MainActor`.
    final class TaskController: ObservableObject, @unchecked Sendable {
        private let active = CancellationSlot()

        nonisolated init() {}

        deinit {
            active.cancel()
        }

        @discardableResult
        nonisolated func run(
            _ startTask: (_ perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void) -> Task<Void, Never>,
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> Task<Void, Never> {
            let slot = active.begin()
            let wrappedPerform: @MainActor @Sendable (String, [String: String]) -> Void = { [weak active] action, payload in
                guard let active, active.finish(ifGeneration: slot), !Task.isCancelled else { return }
                perform(action, payload)
            }
            let task = startTask(wrappedPerform)
            active.store({ task.cancel() }, for: slot)
            return task
        }

        @discardableResult
        nonisolated func handleImport(
            spec: FileImporterSpec,
            result: Result<[URL], any Error>,
            maxInlineTextBytes: Int = FileDialogModifiers.maxInlineTextBytes,
            onBeforeReadURL: (@Sendable (URL) -> Void)? = nil,
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> Task<Void, Never> {
            run(
                { wrappedPerform in
                    spec.handle(
                        result: result,
                        maxInlineTextBytes: maxInlineTextBytes,
                        onBeforeReadURL: onBeforeReadURL,
                        perform: wrappedPerform
                    )
                },
                perform: perform
            )
        }

        @discardableResult
        nonisolated func handleImportCancellation(
            spec: FileImporterSpec,
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> Task<Void, Never> {
            run({ spec.handleCancellation(perform: $0) }, perform: perform)
        }

        @discardableResult
        nonisolated func handleExport(
            spec: FileExporterSpec,
            result: Result<URL, any Error>,
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> Task<Void, Never> {
            run({ spec.handle(result: result, perform: $0) }, perform: perform)
        }

        @discardableResult
        nonisolated func handleExportCancellation(
            spec: FileExporterSpec,
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> Task<Void, Never> {
            run({ spec.handleCancellation(perform: $0) }, perform: perform)
        }

        @discardableResult
        nonisolated func handleMove(
            spec: FileMoverSpec,
            result: Result<URL, any Error>,
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> Task<Void, Never> {
            run({ spec.handle(result: result, perform: $0) }, perform: perform)
        }

        @discardableResult
        nonisolated func handleMoveCancellation(
            spec: FileMoverSpec,
            perform: @escaping @MainActor @Sendable (String, [String: String]) -> Void
        ) -> Task<Void, Never> {
            run({ spec.handleCancellation(perform: $0) }, perform: perform)
        }

        @discardableResult
        nonisolated func cancel() -> Bool {
            active.cancel()
        }
    }

    @MainActor
    static func presentedBinding(local: String, route: Route, host: AppHost) -> Binding<Bool> {
        Binding<Bool>(
            get: { [weak host] in host?.locals.of(route).box(local).value == "true" },
            set: { [weak host] next in
                guard let host else { return }
                let desired = next ? "true" : "false"
                let liveBox = host.locals.of(route).box(local)
                if liveBox.value != desired {
                    host.write(desired, to: local, on: route, moving: false)
                }
            }
        )
    }

    @MainActor
    static func actionDeliverer(
        route: Route,
        host: AppHost,
        args: [String: String]
    ) -> @MainActor @Sendable (String, [String: String]) -> Void {
        { [weak host] action, payload in
            host?.perform(action, args: args, values: payload, on: route)
        }
    }
}

@MainActor
struct FileImporterStep: ViewModifier {
    let spec: FileDialogModifiers.FileImporterSpec
    let route: Route
    let host: AppHost
    let args: [String: String]
    @StateObject private var controller = FileDialogModifiers.TaskController()

    init(
        spec: FileDialogModifiers.FileImporterSpec,
        route: Route,
        host: AppHost,
        args: [String: String]
    ) {
        self.spec = spec
        self.route = route
        self.host = host
        self.args = args
    }

    var isPresented: Bool {
        host.locals.of(route).box(spec.presented).value == "true"
    }

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS) || os(macOS)
        let _ = isPresented
        let presented = FileDialogModifiers.presentedBinding(local: spec.presented, route: route, host: host)
        let spec = self.spec
        let deliver = FileDialogModifiers.actionDeliverer(route: route, host: host, args: args)
        let controller = self.controller
        content.fileImporter(
            isPresented: presented,
            allowedContentTypes: spec.allowedUTTypes,
            allowsMultipleSelection: spec.allowsMultipleSelection,
            onCompletion: { [weak controller] result in
                controller?.handleImport(spec: spec, result: result, perform: deliver)
            },
            onCancellation: { [weak controller] in
                controller?.handleImportCancellation(spec: spec, perform: deliver)
            }
        )
        .onDisappear { [weak controller] in
            controller?.cancel()
        }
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
    @StateObject private var controller = FileDialogModifiers.TaskController()

    init(
        spec: FileDialogModifiers.FileExporterSpec,
        route: Route,
        host: AppHost,
        args: [String: String]
    ) {
        self.spec = spec
        self.route = route
        self.host = host
        self.args = args
    }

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
        let deliver = FileDialogModifiers.actionDeliverer(route: route, host: host, args: args)
        let controller = self.controller
        content.fileExporter(
            isPresented: presented,
            item: document,
            contentTypes: [spec.contentType.utType],
            defaultFilename: spec.defaultFilename,
            onCompletion: { [weak controller] result in
                controller?.handleExport(spec: spec, result: result, perform: deliver)
            },
            onCancellation: { [weak controller] in
                controller?.handleExportCancellation(spec: spec, perform: deliver)
            }
        )
        .onDisappear { [weak controller] in
            controller?.cancel()
        }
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
    @StateObject private var controller = FileDialogModifiers.TaskController()

    init(
        spec: FileDialogModifiers.FileMoverSpec,
        route: Route,
        host: AppHost,
        args: [String: String]
    ) {
        self.spec = spec
        self.route = route
        self.host = host
        self.args = args
    }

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
        let deliver = FileDialogModifiers.actionDeliverer(route: route, host: host, args: args)
        let controller = self.controller
        content.fileMover(
            isPresented: presented,
            file: fileURL,
            onCompletion: { [weak controller] result in
                controller?.handleMove(spec: spec, result: result, perform: deliver)
            },
            onCancellation: { [weak controller] in
                controller?.handleMoveCancellation(spec: spec, perform: deliver)
            }
        )
        .onDisappear { [weak controller] in
            controller?.cancel()
        }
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
