import Foundation
import OpenFeature
import LDSwiftEventSource
@testable import OFREPClientProvider

/// Records the OFREP requests and answers them with `respond`.
final class RecordingNetworkingService: NetworkingService {
    struct Reply {
        var status = 200
        var body: String
        var etag: String? = "\"etag-1\""
        var delay: TimeInterval = 0
    }

    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private var responder: (URLRequest, Int) -> Reply

    init(respond: @escaping (URLRequest, Int) -> Reply) {
        self.responder = respond
    }

    convenience init(body: String) {
        self.init { _, _ in Reply(body: body) }
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func respond(_ respond: @escaping (URLRequest, Int) -> Reply) {
        lock.lock()
        responder = respond
        lock.unlock()
    }

    func doRequest(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.lock()
        recorded.append(request)
        let index = recorded.count - 1
        let reply = responder(request, index)
        lock.unlock()
        if reply.delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(reply.delay * 1_000_000_000))
        }
        let headers = reply.etag.map { ["ETag": $0] } ?? [:]
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil,
                                       headerFields: headers)!
        return (Data(reply.body.utf8), response)
    }
}

/// Creates SSE streams driven by the test. A stream opens as soon as it starts, unless `refuseConnections` is set.
final class MockSseStreamFactory: SseStreamFactory {
    final class Stream: SseStream {
        let url: URL
        let handler: LDSwiftEventSource.EventHandler
        private let lock = NSLock()
        private var stopped = false
        private let autoOpen: Bool

        fileprivate init(url: URL, handler: LDSwiftEventSource.EventHandler, autoOpen: Bool) {
            self.url = url
            self.handler = handler
            self.autoOpen = autoOpen
        }

        /// True once the provider stopped the stream.
        var isEnded: Bool {
            lock.lock()
            defer { lock.unlock() }
            return stopped
        }

        func start() {
            if autoOpen {
                handler.onOpened()
            }
        }

        func stop() {
            lock.lock()
            stopped = true
            lock.unlock()
        }

        func send(_ data: String, id: String = "", event: String = "message") {
            handler.onMessage(eventType: event, messageEvent: MessageEvent(data: data, lastEventId: id))
        }

        /// The connection drops; the library would now reconnect on its own.
        func drop() {
            handler.onClosed()
        }

        /// The library reconnected.
        func reopen() {
            handler.onOpened()
        }
    }

    private let lock = NSLock()
    private var allStreams: [Stream] = []
    private var refusing = false

    var streams: [Stream] {
        lock.lock()
        defer { lock.unlock() }
        return allStreams
    }

    var openStreams: [Stream] { streams.filter { !$0.isEnded } }

    /// When true, new streams start without opening.
    func refuseConnections(_ refuse: Bool) {
        lock.lock()
        refusing = refuse
        lock.unlock()
    }

    func makeStream(url: URL, handler: LDSwiftEventSource.EventHandler) -> SseStream {
        lock.lock()
        defer { lock.unlock() }
        let stream = Stream(url: url, handler: handler, autoOpen: !refusing)
        allStreams.append(stream)
        return stream
    }
}

enum SseFixtures {
    static let endpoint = "http://localhost:1031/"
    static let streamURL = "https://sse.example.com/stream?channels=env_abc&token=secret"

    static func body(flagValue: Bool = true, streams: String? = nil) -> String {
        let streamsJSON = streams.map { ", \"eventStreams\": \($0)" } ?? ""
        return """
        {"flags": [{"key": "my-flag", "value": \(flagValue), "reason": "STATIC", "variant": "v"}]\(streamsJSON)}
        """
    }

    static func sseStreams(_ url: String = streamURL, inactivityDelaySec: Int? = nil) -> String {
        let delay = inactivityDelaySec.map { ", \"inactivityDelaySec\": \($0)" } ?? ""
        return "[{\"type\": \"sse\", \"url\": \"\(url)\"\(delay)}]"
    }

    static func refetchEvent(etag: String? = nil, lastModified: String? = nil) -> String {
        var fields = ["\"type\": \"refetchEvaluation\""]
        if let etag = etag {
            fields.append("\"etag\": \(etag)")
        }
        if let lastModified = lastModified {
            fields.append("\"lastModified\": \(lastModified)")
        }
        return "{" + fields.joined(separator: ", ") + "}"
    }

    static func options(network: NetworkingService, transport: SseStreamFactory,
                        pollInterval: TimeInterval = 0, inactivityDelay: TimeInterval? = nil,
                        parser: SseEventParser = DefaultSseEventParser()) -> OfrepProviderOptions {
        var options = OfrepProviderOptions(
            endpoint: endpoint, pollInterval: pollInterval, headers: ["Authorization": "Bearer ofrep"],
            networkService: network, inactivityDelay: inactivityDelay, sseEventParser: parser)
        options.sseStreamFactory = transport
        options.sseRefetchDebounce = 0.05
        return options
    }

    static let context = ImmutableContext(targetingKey: "user-1")
}

/// Waits until `condition` holds, or fails after `timeout`.
@discardableResult
func eventually(timeout: TimeInterval = 2, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() {
            return true
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}

func pause(_ seconds: TimeInterval) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}

extension URLRequest {
    func queryValue(_ name: String) -> String? {
        url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
            .queryItems?.first { $0.name == name }?.value
    }

    var hasSseMetadata: Bool {
        queryValue("flagConfigEtag") != nil || queryValue("flagConfigLastModified") != nil
    }
}
