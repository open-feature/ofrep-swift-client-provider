import Foundation

/// A message received on an SSE stream, as framed by the
/// [SSE specification](https://html.spec.whatwg.org/multipage/server-sent-events.html).
public struct SseMessage: Equatable {
    /// The last event ID seen on the stream (`id:` field), if any.
    public let id: String?
    /// The event type (`event:` field); `message` when absent.
    public let event: String
    /// The `data:` lines, joined with `\n`.
    public let data: String

    public init(id: String? = nil, event: String = "message", data: String) {
        self.id = id
        self.event = event
        self.data = data
    }
}

/// An OFREP event received over SSE
public struct OfrepSseEvent: Equatable {
    /// The event type that makes the provider re-fetch the flags.
    public static let refetchEvaluation = "refetchEvaluation"

    /// The OFREP event type. Only `refetchEvaluation` is acted on; other types are ignored.
    public let type: String
    /// Sent as the `flagConfigEtag` query parameter of the re-fetch.
    public let etag: String?
    /// Sent as the `flagConfigLastModified` query parameter of the re-fetch:
    /// Unix seconds or an ISO 8601 date, as received.
    public let lastModified: String?

    public init(type: String, etag: String? = nil, lastModified: String? = nil) {
        self.type = type
        self.etag = etag
        self.lastModified = lastModified
    }

    /// Decodes the default OFREP JSON payload:
    /// `{"type": "refetchEvaluation", "etag": "...", "lastModified": 1771622898}`.
    /// `lastModified` may be a number or a string. Use it from a custom ``SseEventParser``
    /// once the OFREP payload has been unwrapped from a vendor envelope.
    public static func decode(json: Data) throws -> OfrepSseEvent {
        let payload = try JSONDecoder().decode(Payload.self, from: json)
        return OfrepSseEvent(type: payload.type, etag: payload.etag, lastModified: payload.lastModified?.value)
    }

    private struct Payload: Decodable {
        let type: String
        let etag: String?
        let lastModified: StringOrNumber?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try container.decode(String.self, forKey: .type)
            etag = try? container.decodeIfPresent(String.self, forKey: .etag)
            lastModified = try? container.decodeIfPresent(StringOrNumber.self, forKey: .lastModified)
        }

        private enum CodingKeys: String, CodingKey {
            case type, etag, lastModified
        }
    }

    private struct StringOrNumber: Decodable {
        let value: String

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let string = try? container.decode(String.self) {
                value = string
            } else if let integer = try? container.decode(Int64.self) {
                value = String(integer)
            } else {
                let double = try container.decode(Double.self)
                value = double.rounded() == double && abs(double) < 1e15 ? String(Int64(double)) : String(double)
            }
        }
    }
}

/// Turns a raw SSE message into an ``OfrepSseEvent``.
///
/// Supply your own through ``OfrepProviderOptions/sseEventParser`` when the SSE service wraps the
/// OFREP payload in its own envelope or encodes it differently. Called from background threads.
public protocol SseEventParser {
    /// Returns the OFREP event carried by `message`, or nil to ignore the message.
    /// A thrown error also ignores the message.
    func parse(_ message: SseMessage) throws -> OfrepSseEvent?
}

/// Parses the SSE `data` as the OFREP JSON payload.
public struct DefaultSseEventParser: SseEventParser {
    public init() {}

    public func parse(_ message: SseMessage) throws -> OfrepSseEvent? {
        try OfrepSseEvent.decode(json: Data(message.data.utf8))
    }
}

/// The SSE metadata sent along a re-fetch triggered by an SSE event.
struct SseRefetchMetadata: Equatable {
    let etag: String?
    let lastModified: String?
}
