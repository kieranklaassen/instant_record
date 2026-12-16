import Foundation

extension FileStore {
    // MARK: - HTTP & Transfer Helpers

    func request(
        _ method: String,
        type: String,
        id: String,
        query: [(String, String)] = [],
        suffix: String = ""
    ) throws -> URLRequest {
        guard let url = serverURL(type: type, id: id, query: query, suffix: suffix) else {
            throw FileStoreError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        return request
    }

    func requireSuccess(_ response: HTTPURLResponse) throws {
        guard (200..<300).contains(response.statusCode) else {
            throw FileStoreError.httpError(status: response.statusCode, message: nil)
        }
    }

    func requireFile(_ response: HTTPURLResponse, type: String, id: String) throws {
        if response.statusCode == 404 {
            throw FileStoreError.fileMissing(type: type, id: id)
        }
        try requireSuccess(response)
    }

    /// The server may ask for smaller pieces, never larger ones.
    static func narrowed(_ step: Int, to advertised: Int?) -> Int {
        guard let advertised, advertised > 0 else { return step }
        return min(step, advertised)
    }

    static func validateContentRange(
        _ header: String?,
        expectedFrom: Int64,
        expectedTo: Int64,
        expectedTotal: Int64
    ) throws {
        guard let rawHeader = header else {
            throw FileStoreError.httpError(
                status: 206,
                message: "Missing Content-Range (expected bytes \(expectedFrom)-\(expectedTo)/\(expectedTotal))"
            )
        }
        guard let parsed = parseContentRange(rawHeader),
              parsed.from == expectedFrom,
              parsed.to == expectedTo,
              parsed.total == expectedTotal else {
            throw FileStoreError.httpError(
                status: 206,
                message: "Unexpected Content-Range '\(rawHeader)' (expected bytes \(expectedFrom)-\(expectedTo)/\(expectedTotal))"
            )
        }
    }

    private static func parseContentRange(_ header: String) -> (from: Int64, to: Int64, total: Int64)? {
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard let space = trimmed.firstIndex(of: " ") else { return nil }
        let unit = trimmed[..<space]
        guard unit.lowercased() == "bytes" else { return nil }
        let spec = trimmed[trimmed.index(after: space)...]
        let slashParts = spec.split(separator: "/", omittingEmptySubsequences: false)
        guard slashParts.count == 2 else { return nil }
        let dashParts = slashParts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard dashParts.count == 2 else { return nil }
        guard let from = parseNonNegativeDecimal(dashParts[0]),
              let to = parseNonNegativeDecimal(dashParts[1]),
              let total = parseNonNegativeDecimal(slashParts[1]),
              from <= to,
              to < total else {
            return nil
        }
        return (from: from, to: to, total: total)
    }

    private static func parseNonNegativeDecimal(_ slice: Substring) -> Int64? {
        guard !slice.isEmpty,
              slice.utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }) else {
            return nil
        }
        return Int64(slice)
    }

    internal static func validateUploadOffset(_ offset: Int64, fileSize: Int64, complete: Bool) throws {
        if complete {
            guard offset >= 0 else {
                throw FileStoreError.invalidUploadOffset(offset: offset, size: fileSize)
            }
            return
        }
        guard offset >= 0 && offset < fileSize else {
            throw FileStoreError.invalidUploadOffset(offset: offset, size: fileSize)
        }
    }
}
