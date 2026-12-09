import Foundation

public struct OfrepProviderOptions {
    public let endpoint: String
    public var pollInterval: TimeInterval
    public var headers: [String: String]?
    /// Per-request timeout in seconds.
    public var timeout: TimeInterval
    public var networkService: NetworkingService?

    public init(
        endpoint: String,
        pollInterval: TimeInterval = 0,
        headers: [String: String] = [:],
        timeout: TimeInterval = 10,
        networkService: NetworkingService? = URLSession.shared) {
        self.endpoint = endpoint
        self.pollInterval = pollInterval
        self.headers = headers
        self.timeout = timeout
        self.networkService = networkService
    }
}
