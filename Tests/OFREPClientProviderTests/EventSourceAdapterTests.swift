import Foundation
import Testing
import LDSwiftEventSource
@testable import OFREPClientProvider

@Suite struct EventSourceAdapterTests {
    private final class NoopHandler: EventHandler {
        func onOpened() {}
        func onClosed() {}
        func onMessage(eventType: String, messageEvent: MessageEvent) {}
        func onComment(comment: String) {}
        func onError(error: Error) {}
    }

    /// Records the messages and ignores them.
    private final class RecordingParser: SseEventParser {
        var messages: [SseMessage] = []

        func parse(_ message: SseMessage) throws -> OfrepSseEvent? {
            messages.append(message)
            return nil
        }
    }

    private let url = URL(string: "https://sse.example.com/stream?token=secret")!

    @Test func configuresBackoffWithoutOFREPHeaders() {
        let config = EventSourceStreamFactory().config(url: url, handler: NoopHandler())
        #expect(config.url == url)
        #expect(config.reconnectTime == 1)
        #expect(config.maxReconnectTime == 60)
        #expect(config.headers.isEmpty)
        #expect(config.method == "GET")
    }

    @Test func handlesTheLibraryCallbacks() throws {
        let factory = MockSseStreamFactory()
        let parser = RecordingParser()
        let manager = SseManager(factory: factory, parser: parser)
        var refetches = 0
        manager.onRefetch = { _ in refetches += 1 }
        manager.connect(to: [url])
        let stream = try #require(factory.streams.first)
        #expect(manager.isConnected)

        stream.send("{}", id: "evt-1")
        stream.send("x", event: "update")
        stream.handler.onComment(comment: "heartbeat")
        stream.handler.onError(error: UnsuccessfulResponseError(responseCode: 500))
        stream.drop()
        #expect(!manager.isConnected)
        stream.reopen()

        #expect(manager.isConnected)
        #expect(refetches == 1)
        #expect(parser.messages == [
            SseMessage(id: "evt-1", event: "message", data: "{}"),
            SseMessage(id: nil, event: "update", data: "x"),
        ])
    }

    @Test func makesAnEventSource() {
        let stream = EventSourceStreamFactory().makeStream(url: url, handler: NoopHandler())
        #expect(stream is EventSource)
        stream.stop()
    }
}
