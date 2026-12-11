import Foundation
import InstantRecordNative
import os

/// The compiled app's C library (instant_record_native.h) as the host's engine.
final class LibraryEngine: Engine {
    private struct ExchangeState: @unchecked Sendable {
        var installed = false
        var owner: ObjectIdentifier?
        var answer: ((String) -> String)?
        // The library hands back one request at a time, always on the engine's
        // thread, so one C-owned reply buffer is kept alive until the next call.
        var response: UnsafeMutablePointer<CChar>?
    }

    private static let exchangeState = OSAllocatedUnfairLock<ExchangeState>(initialState: ExchangeState())

    deinit {
        let me = ObjectIdentifier(self)
        // Release any dropped handler outside the unfair lock to avoid
        // re-entrant deinit deadlocks if the closure retained an engine.
        let dropped: ((String) -> String)? = Self.exchangeState.withLock { state in
            guard state.owner == me else { return nil }
            let previous = state.answer
            state.owner = nil
            state.answer = nil
            return previous
        }
        _ = dropped
    }

    func onExchange(_ answer: @escaping (String) -> String) {
        let me = ObjectIdentifier(self)
        let dropped: ((String) -> String)? = Self.exchangeState.withLock { state in
            let previous = state.answer
            state.owner = me
            state.answer = answer
            if !state.installed {
                state.installed = true
                // The library takes a C function, which cannot capture. Install the
                // stateless trampoline once so deinit never races C's global pointer
                // or frees a response buffer C is about to copy.
                ir_set_exchange({ request, _ in
                    let handler = LibraryEngine.exchangeState.withLock { $0.answer }
                    guard let handler else { return nil }
                    let reply = handler(request.map { String(cString: $0) } ?? "")
                    return LibraryEngine.exchangeState.withLock { state in
                        free(state.response)
                        state.response = strdup(reply)
                        return UnsafePointer(state.response)
                    }
                }, nil)
            }
            return previous
        }
        _ = dropped
    }

    func boot(database: String) -> Bool { ir_boot(database) == 0 }
    func open(database: String) -> Bool { ir_open(database) == 0 }
    func call(_ entry: String, _ input: String) -> String? { ir_call(entry, input).map { String(cString: $0) } }
    func notice() -> String { ir_notice().map { String(cString: $0) } ?? "" }
    func reads() -> String { ir_reads().map { String(cString: $0) } ?? "" }
    func error() -> String { ir_error().map { String(cString: $0) } ?? "" }
    func pages(of database: String) -> EnginePages? { LibraryPages(database) }
}

/// The library's database, page by page, for a release taken over the air.
final class LibraryPages: EnginePages {
    private var pages: OpaquePointer?
    private var size = 0
    private var leasedCount: UInt32 = 0

    init?(_ database: String) {
        pages = ir_pages_open(database)
        if pages == nil { return nil }
    }

    deinit {
        close()
    }

    func begin() -> (size: Int, count: Int, version: Int)? {
        guard let pages else { return nil }
        var size: UInt32 = 0, count: UInt32 = 0, version: UInt32 = 0
        guard ir_pages_begin(pages, &size, &count, &version) == 0 else { return nil }
        guard size > 0, count > 0 else {
            ir_pages_rollback(pages)
            return nil
        }
        self.size = Int(size)
        self.leasedCount = count
        return (Int(size), Int(count), Int(version))
    }

    func read(first: Int, count: Int) -> Data? {
        guard let pages, size > 0,
              let firstPage = UInt32(exactly: first), firstPage >= 1,
              let pageCount = UInt32(exactly: count), pageCount >= 1,
              firstPage <= leasedCount, pageCount <= leasedCount - firstPage + 1 else { return nil }
        let (byteCount, overflow) = count.multipliedReportingOverflow(by: size)
        guard !overflow, byteCount > 0 else { return nil }
        var data = Data(count: byteCount)
        let failed = data.withUnsafeMutableBytes { bytes -> Int32 in
            guard let base = bytes.baseAddress else { return 1 }
            return ir_pages_read(pages, firstPage, pageCount, base)
        }
        return failed == 0 ? data : nil
    }

    func commit(_ numbers: [UInt32], _ data: Data, count: Int) -> Bool {
        guard let pages else { return false }
        guard size > 0, !numbers.isEmpty,
              let written = UInt32(exactly: numbers.count),
              let totalPages = UInt32(exactly: count), totalPages >= 1 else {
            rollback()
            return false
        }
        let (expected, overflow) = numbers.count.multipliedReportingOverflow(by: size)
        guard !overflow, data.count == expected else {
            rollback()
            return false
        }
        return data.withUnsafeBytes { bytes in
            guard let dataBase = bytes.baseAddress else {
                rollback()
                return false
            }
            return numbers.withUnsafeBufferPointer { pageNumbers in
                guard let numberBase = pageNumbers.baseAddress else {
                    rollback()
                    return false
                }
                let committed = ir_pages_commit(pages, written, numberBase, dataBase, totalPages) == 0
                leasedCount = 0
                return committed
            }
        }
    }

    func rollback() {
        leasedCount = 0
        guard let pages else { return }
        ir_pages_rollback(pages)
    }

    func copy(to path: String) -> Bool {
        guard let pages else { return false }
        return ir_pages_copy(pages, path) == 0
    }

    func close() {
        guard let pages else { return }
        ir_pages_close(pages)
        self.pages = nil
        self.size = 0
        self.leasedCount = 0
    }
}
