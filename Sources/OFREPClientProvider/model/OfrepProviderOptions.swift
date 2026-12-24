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
    /// On by default. When false, `cacheStorage` is never read, written or cleared.
    public var cacheEnabled: Bool
    /// In memory by default: nothing survives a restart unless the app supplies persistent storage.
    public var cacheStorage: CacheStorage
    public var cacheTTL: TimeInterval
    /// Defaults to `defaultCacheKey`: the endpoint, the auth headers and the targeting key.
    public var cacheKeyGenerator: (CacheKeyInput) -> String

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
        sseEventParser: SseEventParser = DefaultSseEventParser(),
        cacheEnabled: Bool = true,
        cacheStorage: CacheStorage = InMemoryCacheStorage(),
        cacheTTL: TimeInterval = 30 * 24 * 60 * 60,
        cacheKeyGenerator: @escaping (CacheKeyInput) -> String = OfrepProviderOptions.defaultCacheKey) {
        self.endpoint = endpoint
        self.pollInterval = pollInterval
        self.headers = headers
        self.timeout = timeout
        self.networkService = networkService
        self.inactivityDelay = inactivityDelay
        self.sseEventParser = sseEventParser
        self.cacheEnabled = cacheEnabled
        self.cacheStorage = cacheStorage
        self.cacheTTL = cacheTTL
        self.cacheKeyGenerator = cacheKeyGenerator
    }
}
