import Compression
import Foundation

extension Releases {
    /// What makes a file of this release from one of the release before, by
    /// their digests. It is fetched as a file is.
    public struct Patch: Codable, Equatable, Sendable {
        public let from: String
        public let patch: String
    }

    /// A file from the release in use and a patch, or nothing: a patch that is
    /// missing, or does not give the file's digest, is done without.
    func patched(_ digest: String, _ list: List, _ before: (folder: URL, list: List)?) async -> Data? {
        guard let patch = list.patches?[digest], Self.digest(patch.patch),
              let before, let path = before.list.files.first(where: { $0.value == patch.from })?.key,
              let old = try? Data(contentsOf: before.folder.appending(path: path)),
              let steps = try? await fetch(source.appending(path: "files").appending(path: patch.patch)),
              Self.sum(steps) == patch.patch, let made = ReleasePatch.apply(steps, to: old), Self.sum(made) == digest else { return nil }
        return made
    }
}

/// Reads what Ruby's ReleasePatch writes: what to copy from an old file, and
/// what to put between. Every number in it is checked before it is used.
enum ReleasePatch {
    static func apply(_ patch: Data, to old: Data, most: Int = Releases.most) -> Data? {
        let patch = [UInt8](patch), old = [UInt8](old)
        guard patch.count >= 12, Array(patch[0..<4]) == Array("IRP1".utf8) else { return nil }
        let claimed = patch[4..<12].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard claimed <= UInt64(most) else { return nil }
        let size = Int(claimed)
        // Steps are no longer than the file and its copies' numbers.
        guard let steps = inflate(Array(patch[12...]), most: most) else { return nil }

        var out = [UInt8](), at = 0, from = 0
        out.reserveCapacity(size)
        func number() -> Int? {
            var value: UInt64 = 0
            for shift in stride(from: UInt64(0), through: 56, by: 7) {
                guard at < steps.count else { return nil }
                let byte = steps[at]
                at += 1
                value |= UInt64(byte & 127) << shift
                if byte < 128 { return value <= UInt64(Int32.max) ? Int(value) : nil }
            }
            return nil
        }
        while out.count < size {
            guard let length = number(), length <= steps.count - at, length <= size - out.count else { return nil }
            out.append(contentsOf: steps[at..<(at + length)])
            at += length
            guard let copied = number() else { return nil }
            // Nothing new and nothing copied would go on for ever.
            if copied == 0 {
                guard length > 0 else { return nil }
                continue
            }
            guard let away = number() else { return nil }
            from += away % 2 == 0 ? away / 2 : -(away / 2) - 1
            guard from >= 0, copied <= size - out.count, from <= old.count, copied <= old.count - from else { return nil }
            out.append(contentsOf: old[from..<(from + copied)])
            from += copied
        }
        return at == steps.count ? out.withUnsafeBufferPointer { Data(buffer: $0) } : nil
    }

    private static func inflate(_ deflated: [UInt8], most: Int) -> [UInt8]? {
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(stream) }
        var out = [UInt8]()
        var piece = [UInt8](repeating: 0, count: 262_144)
        return deflated.withUnsafeBufferPointer { source in
            guard let start = source.baseAddress else { return nil }
            stream.pointee.src_ptr = start
            stream.pointee.src_size = source.count
            while true {
                let status = piece.withUnsafeMutableBufferPointer { room in
                    stream.pointee.dst_ptr = room.baseAddress!
                    stream.pointee.dst_size = room.count
                    return compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                }
                let wrote = piece.count - stream.pointee.dst_size
                guard status != COMPRESSION_STATUS_ERROR, out.count + wrote <= most else { return nil }
                out.append(contentsOf: piece[0..<wrote])
                if status == COMPRESSION_STATUS_END { return stream.pointee.src_size == 0 ? out : nil }
                // Cut short: there is no more to read and it is not the end.
                if wrote == 0 { return nil }
            }
        }
    }
}
