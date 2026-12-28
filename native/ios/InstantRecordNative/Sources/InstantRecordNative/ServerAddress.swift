import Foundation

/// Normalizes and validates HTTP(S) server base addresses before they are
/// stored or used to build endpoints.
public enum ServerAddress {
    /// Returns a canonical HTTP(S) base URL string with lowercased scheme and
    /// host and no trailing slashes, or `nil` when `raw` is not a valid HTTP(S)
    /// base address.
    public static func normalized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = URL.trimASCIIEdgeWhitespace(raw, strippingTrailingSlashes: true)
        guard HTTPHeader.isAddress(trimmed),
              let url = URL.web(String(trimmed)),
              let parsed = Origin.validatedEndpoint(url.absoluteString)
        else { return nil }
        var components = parsed.components
        components.scheme = parsed.origin.scheme
        components.encodedHost = parsed.encodedHost.lowercased()
        guard let canonical = components.string,
              Origin.validatedEndpoint(canonical) != nil
        else { return nil }
        return canonical
    }
}
