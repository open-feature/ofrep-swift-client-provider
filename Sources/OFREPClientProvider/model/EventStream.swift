import Foundation

/// A real-time change notification endpoint advertised in a bulk evaluation response
struct EventStream: Codable, Equatable {
    static let sseType = "sse"

    /// The push mechanism. Only `sse` is supported; other types are ignored
    var type: String?
    /// The full connection URL
    var url: String?
    /// The connection URL split in parts
    var endpoint: Endpoint?
    /// Seconds in the background after which the connection is closed
    var inactivityDelaySec: Int?

    struct Endpoint: Codable, Equatable {
        /// scheme://host[:port]. When absent, the origin of the OFREP endpoint is used.
        let origin: String?
        /// Path and query.
        let requestUri: String
    }

    /// The URL to connect to, or nil if this is not an SSE stream or its URL can't be built.
    func resolvedSseURL(baseURL: URL?) -> URL? {
        guard type == Self.sseType else { return nil }
        if let url = url {
            return Self.absoluteURL(url)
        }
        guard let endpoint = endpoint,
              let origin = endpoint.origin ?? URL(string: "/", relativeTo: baseURL)?.absoluteString else { return nil }
        let trimmedOrigin = origin.hasSuffix("/") ? String(origin.dropLast()) : origin
        let requestUri = endpoint.requestUri.hasPrefix("/") ? endpoint.requestUri : "/" + endpoint.requestUri
        return Self.absoluteURL(trimmedOrigin + requestUri)
    }

    private static func absoluteURL(_ string: String) -> URL? {
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else {
            return nil
        }
        return url
    }
}

/// Extend EventStream so that a malformed entry decodes with nil fields and is ignored instead of throwing
extension EventStream {
    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        type = try? container?.decodeIfPresent(String.self, forKey: .type)
        url = try? container?.decodeIfPresent(String.self, forKey: .url)
        endpoint = try? container?.decodeIfPresent(Endpoint.self, forKey: .endpoint)
        inactivityDelaySec = try? container?.decodeIfPresent(Int.self, forKey: .inactivityDelaySec)
    }
}
