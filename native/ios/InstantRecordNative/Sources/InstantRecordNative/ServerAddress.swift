import Foundation

/// Normalizes and validates HTTP(S) server base addresses before they are
/// stored or used to build endpoints.
public enum ServerAddress {
    /// Returns a canonical HTTP(S) base URL string without trailing slashes,
    /// or `nil` when `raw` is not a valid HTTP(S) base address.
    public static func normalized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = URL.trimASCIIEdgeWhitespace(raw, strippingTrailingSlashes: true)
        guard !trimmed.isEmpty,
              let url = URL.web(String(trimmed))
        else { return nil }
        let address = url.absoluteString
        guard Origin.validatedEndpoint(address) != nil else { return nil }
        return address
    }
}
