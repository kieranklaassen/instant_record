import CoreImage.CIFilterBuiltins
import PhotosUI
import SwiftUI

/// One photo, as a small JPEG in base64, which is what a value can hold. A
/// large file is sync_file's.
struct Photo: View {
    @MainActor
    final class Loader: ObservableObject {
        typealias Load = @MainActor () async throws -> Data?
        typealias Encode = @Sendable (Data) async -> String?

        private let active = CancellationSlot()
        private let encode: Encode

        init(encode: @escaping Encode = { Loader.encodePhoto($0) }) {
            self.encode = encode
        }

        deinit {
            active.cancel()
        }

        @discardableResult
        func select(_ load: Load?, put: @escaping @MainActor (String) -> Void) -> Task<Void, Never>? {
            guard let load else {
                active.cancel()
                return nil
            }
            let encode = self.encode
            return active.start { [weak self] slot in
                let data = try? await load()
                guard let data, self?.active.isCurrent(slot) == true, !Task.isCancelled else { return }
                let encoded = await Self.runOffMain(data, using: encode)
                guard let self, self.active.isCurrent(slot), !Task.isCancelled, let encoded else { return }
                put(encoded)
            }
        }

        @discardableResult
        func cancel() -> Bool {
            active.cancel()
        }

        nonisolated static func encodePhoto(_ data: Data) -> String? {
            guard !Task.isCancelled else { return nil }
            guard let small = Picture.small(data), !Task.isCancelled else { return nil }
            return small.base64EncodedString()
        }

        private nonisolated static func runOffMain(
            _ data: Data,
            using encode: @escaping Encode
        ) async -> String? {
            guard !Task.isCancelled else { return nil }
            let work = Task.detached(priority: Task.currentPriority) {
                guard !Task.isCancelled else { return nil as String? }
                return await encode(data)
            }
            return await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
        }
    }

    let label: String
    let put: (String) -> Void
    @State private var chosen: PhotosPickerItem?
    @StateObject private var loader = Loader()
    var body: some View {
        PhotosPicker(selection: $chosen, matching: .images) { Label(label, systemImage: "photo.on.rectangle") }
            .onChange(of: chosen) { _, item in
                loader.select(item.map { selected in { try await selected.loadTransferable(type: Data.self) } }, put: put)
            }
            .onDisappear {
                if loader.cancel() {
                    chosen = nil
                }
            }
    }
}

enum Picture {
    /// At most `side` points a side.
    static func small(_ data: Data, side: CGFloat = 1024) -> Data? {
        guard side.isFinite, side > 0 else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(file) ? out as Data : nil
    }
}

struct Code: View {
    @MainActor
    private final class ImageCache {
        private final class Entry {
            let image: CGImage
            init(_ image: CGImage) { self.image = image }
        }

        let limit: Int
        let maxUTF8Bytes: Int
        private let storage: NSCache<NSString, Entry>

        init(limit: Int, costLimit: Int, maxUTF8Bytes: Int) {
            self.limit = limit
            self.maxUTF8Bytes = maxUTF8Bytes
            let cache = NSCache<NSString, Entry>()
            cache.countLimit = max(0, limit)
            cache.totalCostLimit = max(0, costLimit)
            self.storage = cache
        }

        func get(_ key: String) -> CGImage? {
            guard limit > 0, key.utf8.count <= maxUTF8Bytes else { return nil }
            return storage.object(forKey: key as NSString)?.image
        }

        func insert(_ image: CGImage, for key: String) {
            guard limit > 0, key.utf8.count <= maxUTF8Bytes else { return }
            let cost = max(1, image.bytesPerRow * image.height)
            storage.setObject(Entry(image), forKey: key as NSString, cost: cost)
        }

        func clear() {
            storage.removeAllObjects()
        }
    }

    static let cacheLimit = 32
    static let cacheCostLimit = 4 * 1024 * 1024
    static let maxCachedTextBytes = 1024

    @MainActor private static let context = CIContext()
    @MainActor private static let cache = ImageCache(
        limit: cacheLimit,
        costLimit: cacheCostLimit,
        maxUTF8Bytes: maxCachedTextBytes
    )

    let text: String
    var body: some View {
        if let image = Self.image(text) { Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit() }
    }

    @MainActor
    static func clearCache() {
        cache.clear()
    }

    @MainActor
    static func image(_ text: String) -> CGImage? {
        guard !text.isEmpty else { return nil }
        if let cached = cache.get(text) {
            return cached
        }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let image = filter.outputImage.flatMap({ context.createCGImage($0, from: $0.extent) }) else {
            return nil
        }
        cache.insert(image, for: text)
        return image
    }
}
