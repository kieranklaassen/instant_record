import Foundation
import InstantRecordNative

/// The compiled app's C library (instant_record_native.h) as the host's engine.
final class LibraryEngine: Engine {
    // The library hands back one request at a time, always on the engine's
    // thread, so one answer is kept alive at a time.
    private var answer: (String) -> String = { _ in "0\n" }
    private var response: UnsafeMutablePointer<CChar>?

    func onExchange(_ answer: @escaping (String) -> String) {
        self.answer = answer
        // The library takes a C function, which cannot capture. This engine
        // reaches it as the context the library passes back.
        ir_set_exchange({ request, context in
            guard let context else { return nil }
            let engine = Unmanaged<LibraryEngine>.fromOpaque(context).takeUnretainedValue()
            free(engine.response)
            engine.response = strdup(engine.answer(request.map { String(cString: $0) } ?? ""))
            return UnsafePointer(engine.response)
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    func boot(database: String) -> Bool { ir_boot(database) == 0 }
    func open(database: String) -> Bool { ir_open(database) == 0 }
    func call(_ entry: String, _ input: String) -> String? { ir_call(entry, input).map { String(cString: $0) } }
    func notice() -> String { String(cString: ir_notice()) }
    func reads() -> String { String(cString: ir_reads()) }
    func error() -> String { String(cString: ir_error()) }
    func pages(of database: String) -> EnginePages? { LibraryPages(database) }
}

/// The library's database, page by page, for a release taken over the air.
final class LibraryPages: EnginePages {
    private var pages: OpaquePointer?
    private var size = 0

    init?(_ database: String) {
        pages = ir_pages_open(database)
        if pages == nil { return nil }
    }

    func begin() -> (size: Int, count: Int, version: Int)? {
        var size: UInt32 = 0, count: UInt32 = 0, version: UInt32 = 0
        guard ir_pages_begin(pages, &size, &count, &version) == 0 else { return nil }
        self.size = Int(size)
        return (Int(size), Int(count), Int(version))
    }

    func read(first: Int, count: Int) -> Data? {
        var data = Data(count: count * size)
        let failed = data.withUnsafeMutableBytes { ir_pages_read(pages, UInt32(first), UInt32(count), $0.baseAddress) }
        return failed == 0 ? data : nil
    }

    func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool {
        data.withUnsafeBytes { ir_pages_commit(pages, UInt32(numbers.count), numbers, $0.baseAddress, UInt32(count)) == 0 }
    }

    func rollback() { ir_pages_rollback(pages) }
    func copy(to path: String) -> Bool { ir_pages_copy(pages, path) == 0 }
    func close() {
        ir_pages_close(pages)
        pages = nil
    }
}
