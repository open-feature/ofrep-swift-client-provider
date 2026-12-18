import Foundation
import LDSwiftEventSource

/// Keeps the SSE connections open and reports when the flags must be re-fetched.
final class SseManager {
    private let factory: SseStreamFactory
    private let parser: SseEventParser
    private let lock = NSLock()
    private var connections: [Connection] = []
    /// Called with the event's metadata on `refetchEvaluation`, and with nil when a stream reconnects.
    /// Set it before connecting.
    var onRefetch: ((SseRefetchMetadata?) -> Void)?

    init(factory: SseStreamFactory, parser: SseEventParser) {
        self.factory = factory
        self.parser = parser
    }

    deinit {
        connections.forEach { $0.close() }
    }

    var isConnected: Bool {
        locked { !connections.isEmpty && connections.allSatisfy(\.isOpen) }
    }

    var isActive: Bool {
        locked { !connections.isEmpty }
    }

    var urls: [URL] {
        locked { connections.map(\.url) }
    }

    /// Closes the existing connections, then opens one per URL. The streams are made before the swap, so a
    /// concurrent `close` stops them; a stream stopped before it starts never connects.
    func connect(to urls: [URL]) {
        var seen = Set<URL>()
        let fresh = urls.filter { seen.insert($0).inserted }.map { url -> Connection in
            let connection = Connection(url: url, manager: self)
            connection.stream = factory.makeStream(url: url, handler: connection)
            return connection
        }
        replaceConnections(with: fresh)
        fresh.forEach { $0.stream?.start() }
    }

    func close() {
        replaceConnections(with: [])
    }

    private func replaceConnections(with fresh: [Connection]) {
        let previous = locked { () -> [Connection] in
            defer { connections = fresh }
            return connections
        }
        previous.forEach { $0.close() }
    }

    private func opened(_ connection: Connection) {
        let isReopen = locked { () -> Bool in
            let isReopen = connection.hasOpened
            connection.isOpen = true
            connection.hasOpened = true
            return isReopen
        }
        if isReopen {
            notify(nil, from: connection)
        }
    }

    private func received(_ message: SseMessage, from connection: Connection) {
        guard let event = try? parser.parse(message), event.type == OfrepSseEvent.refetchEvaluation else { return }
        notify(SseRefetchMetadata(etag: event.etag, lastModified: event.lastModified), from: connection)
    }

    private func notify(_ metadata: SseRefetchMetadata?, from connection: Connection) {
        let handler = locked { connections.contains { $0 === connection } ? onRefetch : nil }
        handler?(metadata)
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// One stream's library callbacks. `isOpen` and `hasOpened` are guarded by the manager's lock.
    private final class Connection: EventHandler {
        let url: URL
        weak var manager: SseManager?
        var stream: SseStream?
        var isOpen = false
        var hasOpened = false

        init(url: URL, manager: SseManager) {
            self.url = url
            self.manager = manager
        }

        /// Stops the stream and breaks the stream → handler → stream cycle.
        func close() {
            stream?.stop()
            stream = nil
        }

        func onOpened() {
            manager?.opened(self)
        }

        func onClosed() {
            manager?.locked { isOpen = false }
        }

        func onMessage(eventType: String, messageEvent: MessageEvent) {
            let id = messageEvent.lastEventId.isEmpty ? nil : messageEvent.lastEventId
            manager?.received(SseMessage(id: id, event: eventType, data: messageEvent.data), from: self)
        }

        func onComment(comment: String) {}

        func onError(error: Error) {}
    }
}
