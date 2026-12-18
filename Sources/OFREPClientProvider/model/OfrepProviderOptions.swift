import Foundation

public struct OfrepProviderOptions {
    public let endpoint: String
    public var pollInterval: TimeInterval
    public var headers: [String: String]?
    /// Per-request timeout in seconds.
    public var timeout: TimeInterval
    public var networkService: NetworkingService?
    /// Seconds in the background after which the SSE connections are closed.
    /// Overrides the server's `inactivityDelaySec`; when both are nil, 120 seconds.
    public var inactivityDelay: TimeInterval?
    /// Turns raw SSE messages into OFREP events. Replace it when the SSE service wraps the OFREP payload.
    public var sseEventParser: SseEventParser

    var sseStreamFactory: SseStreamFactory = EventSourceStreamFactory()
    /// Window in which SSE refetch events are merged into one request.
    var sseRefetchDebounce: TimeInterval = 0.1

    public init(
        endpoint: String,
        pollInterval: TimeInterval = 0,
        headers: [String: String] = [:],
        timeout: TimeInterval = 10,
        networkService: NetworkingService? = URLSession.shared,
        inactivityDelay: TimeInterval? = nil,
        sseEventParser: SseEventParser = DefaultSseEventParser()) {
        self.endpoint = endpoint
        self.pollInterval = pollInterval
        self.headers = headers
        self.timeout = timeout
        self.networkService = networkService
        self.inactivityDelay = inactivityDelay
        self.sseEventParser = sseEventParser
    }
}
