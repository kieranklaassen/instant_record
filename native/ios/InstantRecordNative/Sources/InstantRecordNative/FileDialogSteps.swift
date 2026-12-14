import Foundation
import SwiftUI

/// SwiftUI `ViewModifier` steps and local-state binding helpers for
/// `FileDialogModifiers`.
extension FileDialogModifiers {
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

    @MainActor
    fileprivate static func actionDeliverer(
        route: Route,
        host: AppHost,
        args: [String: String]
    ) -> @MainActor @Sendable (String, [String: String]) -> Void {
        { action, payload in
            host.perform(action, args: args, values: payload, on: route)
        }
    }
}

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
        let deliver = FileDialogModifiers.actionDeliverer(route: route, host: host, args: args)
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
        let deliver = FileDialogModifiers.actionDeliverer(route: route, host: host, args: args)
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
        let deliver = FileDialogModifiers.actionDeliverer(route: route, host: host, args: args)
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
