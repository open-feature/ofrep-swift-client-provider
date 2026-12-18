import Foundation
import LDSwiftEventSource
#if canImport(os)
import os.log
#endif

/// One SSE stream, reconnecting on its own until stopped. Not restartable once stopped.
protocol SseStream: AnyObject {
    func start()
    func stop()
}

protocol SseStreamFactory {
    /// `handler` gets `onOpened` on every connect and `onClosed` when an open stream drops.
    func makeStream(url: URL, handler: EventHandler) -> SseStream
}

extension EventSource: SseStream {}

/// SSE over LaunchDarkly's swift-eventsource, which reconnects with exponential backoff and resends `Last-Event-ID`.
struct EventSourceStreamFactory: SseStreamFactory {
    var reconnectTime: TimeInterval = 1
    var maxReconnectTime: TimeInterval = 60

    func makeStream(url: URL, handler: EventHandler) -> SseStream {
        EventSource(config: config(url: url, handler: handler))
    }

    func config(url: URL, handler: EventHandler) -> EventSource.Config {
        var config = EventSource.Config(handler: handler, url: url)
        config.reconnectTime = reconnectTime
        config.maxReconnectTime = maxReconnectTime
        #if canImport(os)
        config.logger = .disabled
        #endif
        return config
    }
}
