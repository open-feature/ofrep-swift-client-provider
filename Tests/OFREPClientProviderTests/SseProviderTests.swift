import Foundation
import Testing
import OpenFeature
@testable import OFREPClientProvider

@Suite(.serialized) struct SseProviderTests {
    private func start(network: RecordingNetworkingService, transport: MockSseStreamFactory,
                       pollInterval: TimeInterval = 0, inactivityDelay: TimeInterval? = nil,
                       parser: SseEventParser = DefaultSseEventParser()) async -> OfrepClientProvider {
        let provider = OfrepClientProvider(options: SseFixtures.options(
            network: network, transport: transport, pollInterval: pollInterval,
            inactivityDelay: inactivityDelay, parser: parser))
        await provider.initialize(initialContext: SseFixtures.context).value
        return provider
    }

    private func connectedStream(_ transport: MockSseStreamFactory, count: Int = 1) async throws -> MockSseStreamFactory.Stream {
        #expect(await eventually { transport.streams.count >= count })
        return try #require(transport.streams.last)
    }

    // MARK: - Connecting

    @Test func connectsToAdvertisedStreamAfterInitialize() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport)

        let stream = try await connectedStream(transport)
        #expect(stream.url.absoluteString == SseFixtures.streamURL)
        #expect(provider.status == .ready)
        await provider.shutdown().value
    }

    @Test func resolvesEndpointAndSkipsUnknownTypes() async throws {
        let streams = """
        [{"type": "websocket", "url": "https://ws.example.com"}, {"type": "sse", "endpoint": {"requestUri": "/sse?c=1"}}]
        """
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: streams))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport)

        let stream = try await connectedStream(transport)
        #expect(stream.url.absoluteString == "http://localhost:1031/sse?c=1")
        await pause(0.1)
        #expect(transport.streams.count == 1)
        await provider.shutdown().value
    }

    @Test func doesNotConnectWithoutEventStreams() async {
        let network = RecordingNetworkingService(body: SseFixtures.body())
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport)

        await pause(0.1)
        #expect(transport.streams.isEmpty)
        await provider.shutdown().value
    }

    // MARK: - Refetch events

    @Test func refetchEventRefetchesWithSseMetadata() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport)
        let stream = try await connectedStream(transport)
        #expect(network.requests.allSatisfy { !$0.hasSseMetadata })

        stream.send(SseFixtures.refetchEvent(etag: #""\"abc\"""#, lastModified: "1771622898"))

        #expect(await eventually { network.requests.count == 2 })
        let refetch = try #require(network.requests.last)
        #expect(refetch.queryValue("flagConfigEtag") == "\"abc\"")
        #expect(refetch.queryValue("flagConfigLastModified") == "1771622898")
        #expect(refetch.value(forHTTPHeaderField: "If-None-Match") == "\"etag-1\"")
        await provider.shutdown().value
    }

    @Test func refetchWithChangedFlagsEmitsConfigurationChanged() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport)
        let stream = try await connectedStream(transport)
        var events: [ProviderEvent] = []
        let lock = NSLock()
        let cancellable = provider.observe().sink { event in
            lock.lock()
            events.append(event)
            lock.unlock()
        }

        network.respond { _, _ in .init(body: SseFixtures.body(flagValue: false, streams: SseFixtures.sseStreams())) }
        stream.send(SseFixtures.refetchEvent())

        #expect(await eventually {
            (try? provider.getBooleanEvaluation(key: "my-flag", defaultValue: true, context: nil).value) == false
        })
        #expect(await eventually {
            lock.lock()
            defer { lock.unlock() }
            return events.contains { if case .configurationChanged = $0 { return true } else { return false } }
        })
        // Same stream URL: the refetch keeps the connection.
        #expect(transport.streams.count == 1)
        cancellable.cancel()
        await provider.shutdown().value
    }

    @Test func ignoresUnknownEventTypesAndUnparsableData() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport)
        let stream = try await connectedStream(transport)

        stream.send(#"{"type": "somethingNew"}"#)
        stream.send("not json")
        await pause(0.3)
        #expect(network.requests.count == 1)
        await provider.shutdown().value
    }

    @Test func customParserIsUsed() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport, parser: EnvelopeSseEventParser())
        let stream = try await connectedStream(transport)

        stream.send(#"{"name": "update", "data": {"type": "refetchEvaluation", "etag": "e9"}}"#)

        #expect(await eventually { network.requests.count == 2 })
        #expect(network.requests.last?.queryValue("flagConfigEtag") == "e9")
        await provider.shutdown().value
    }

    @Test func coalescesBurstsIntoOneRefetch() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport)
        let stream = try await connectedStream(transport)

        for index in 1...5 {
            stream.send(SseFixtures.refetchEvent(etag: "\"e\(index)\""))
        }

        #expect(await eventually { network.requests.count == 2 })
        await pause(0.3)
        #expect(network.requests.count == 2)
        #expect(network.requests.last?.queryValue("flagConfigEtag") == "e5")
        await provider.shutdown().value
    }

    @Test func eventsDuringARefetchRunOnceItEnds() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport)
        let stream = try await connectedStream(transport)
        network.respond { _, _ in .init(body: SseFixtures.body(streams: SseFixtures.sseStreams()), delay: 0.3) }

        stream.send(SseFixtures.refetchEvent(etag: "\"first\""))
        #expect(await eventually { network.requests.count == 2 })
        // The first refetch is still running: these must not be lost, but run as one.
        stream.send(SseFixtures.refetchEvent(etag: "\"second\""))
        await pause(0.1)
        stream.send(SseFixtures.refetchEvent(etag: "\"third\""))

        #expect(await eventually { network.requests.count == 3 })
        await pause(0.5)
        #expect(network.requests.count == 3)
        #expect(network.requests.last?.queryValue("flagConfigEtag") == "third")
        await provider.shutdown().value
    }

    // MARK: - Reconnect and fallback

    @Test func refetchesWithoutMetadataWhenAStreamReopens() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport)
        let stream = try await connectedStream(transport)

        stream.drop()
        #expect(provider.sseManager.isConnected == false)
        stream.reopen()

        #expect(await eventually { network.requests.count == 2 })
        #expect(network.requests.last?.hasSseMetadata == false)
        #expect(provider.sseManager.isConnected)
        #expect(transport.streams.count == 1, "the stream reconnects on its own")
        await provider.shutdown().value
    }

    @Test func pollsOnlyWhileSseIsDown() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport, pollInterval: 0.1)
        let stream = try await connectedStream(transport)

        await pause(0.4)
        #expect(network.requests.count == 1, "no polling while the stream is connected")

        stream.drop()
        #expect(await eventually { network.requests.count >= 3 }, "falls back to polling")
        #expect(network.requests.dropFirst().allSatisfy { !$0.hasSseMetadata })

        stream.reopen()
        await pause(0.15)
        let afterReopen = network.requests.count
        await pause(0.4)
        #expect(network.requests.count == afterReopen, "polling stops once the stream is back")
        await provider.shutdown().value
    }

    @Test func waitsForTheStreamWhenPollingIsDisabled() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport)
        let stream = try await connectedStream(transport)

        stream.drop()
        await pause(0.5)
        #expect(network.requests.count == 1)
        #expect(!stream.isEnded, "the stream keeps reconnecting")
        stream.reopen()
        #expect(await eventually { network.requests.count == 2 })
        await provider.shutdown().value
    }

    @Test func streamsThatNeverOpenFallBackToPolling() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        transport.refuseConnections(true)
        let provider = await start(network: network, transport: transport, pollInterval: 0.1)

        _ = try await connectedStream(transport)
        #expect(await eventually { network.requests.count >= 3 })
        await provider.shutdown().value
    }

    // MARK: - Context change

    @Test func contextChangeReplacesTheStreams() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport)
        let first = try await connectedStream(transport)

        let newURL = "https://sse.example.com/stream?channels=user-2"
        network.respond { _, _ in .init(body: SseFixtures.body(streams: SseFixtures.sseStreams(newURL)), etag: "\"e2\"") }
        await provider.onContextSet(oldContext: SseFixtures.context,
                                    newContext: ImmutableContext(targetingKey: "user-2")).value

        let second = try await connectedStream(transport, count: 2)
        #expect(second.url.absoluteString == newURL)
        #expect(await eventually { first.isEnded })
        #expect(network.requests.last?.hasSseMetadata == false)
        await provider.shutdown().value
    }

    @Test func contextChangeReopensTheStreamsEvenWhenUnchanged() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport)
        let first = try await connectedStream(transport)

        await provider.onContextSet(oldContext: SseFixtures.context,
                                    newContext: ImmutableContext(targetingKey: "user-2")).value

        _ = try await connectedStream(transport, count: 2)
        #expect(await eventually { first.isEnded })
        #expect(transport.openStreams.count == 1)
        await provider.shutdown().value
    }

    @Test func contextChangeWithoutStreamsClosesThem() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport)
        let first = try await connectedStream(transport)

        network.respond { _, _ in .init(body: SseFixtures.body(), etag: "\"e2\"") }
        await provider.onContextSet(oldContext: SseFixtures.context,
                                    newContext: ImmutableContext(targetingKey: "user-2")).value

        #expect(await eventually { first.isEnded })
        await pause(0.1)
        #expect(transport.streams.count == 1)
        await provider.shutdown().value
    }

    // MARK: - Inactivity

    @Test func closesAfterInactivityAndReloadsUnconditionallyOnResume() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport, inactivityDelay: 0.1)
        let first = try await connectedStream(transport)

        provider.handleBackground()
        #expect(await eventually { first.isEnded })
        #expect(provider.sseManager.isActive == false)

        await provider.handleForeground()
        _ = try await connectedStream(transport, count: 2)
        #expect(await eventually { network.requests.count == 2 })
        let reload = try #require(network.requests.last)
        #expect(reload.value(forHTTPHeaderField: "If-None-Match") == nil)
        #expect(reload.hasSseMetadata == false)
        await provider.shutdown().value
    }

    @Test func detectsInactivityOnForegroundWhenTheTimerDidNotRun() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport, inactivityDelay: 60)
        let first = try await connectedStream(transport)

        provider.handleBackground()
        // Simulates an app suspended past the delay: its timer never fired.
        provider.locked { provider.backgroundedAt = Date().addingTimeInterval(-61) }
        await provider.handleForeground()

        #expect(await eventually { first.isEnded })
        _ = try await connectedStream(transport, count: 2)
        #expect(await eventually { network.requests.count == 2 })
        #expect(network.requests.last?.value(forHTTPHeaderField: "If-None-Match") == nil)
        await provider.shutdown().value
    }

    @Test func shortBackgroundKeepsTheStreams() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport, inactivityDelay: 60)
        let first = try await connectedStream(transport)

        provider.handleBackground()
        await provider.handleForeground()

        #expect(await eventually { network.requests.count == 2 })
        #expect(network.requests.last?.value(forHTTPHeaderField: "If-None-Match") == "\"etag-1\"")
        #expect(!first.isEnded)
        #expect(transport.streams.count == 1)
        await provider.shutdown().value
    }

    @Test func inactivityDelayPrecedence() async throws {
        let transport = MockSseStreamFactory()
        let withServerValue = RecordingNetworkingService(
            body: SseFixtures.body(streams: SseFixtures.sseStreams(inactivityDelaySec: 30)))

        let serverOnly = await start(network: withServerValue, transport: transport)
        #expect(serverOnly.locked { serverOnly.effectiveInactivityDelay() } == 30)
        await serverOnly.shutdown().value

        let overridden = await start(network: withServerValue, transport: transport, inactivityDelay: 5)
        #expect(overridden.locked { overridden.effectiveInactivityDelay() } == 5)
        await overridden.shutdown().value

        let defaulted = await start(network: RecordingNetworkingService(body: SseFixtures.body(
            streams: SseFixtures.sseStreams())), transport: transport)
        #expect(defaulted.locked { defaulted.effectiveInactivityDelay() } == 120)
        await defaulted.shutdown().value
    }

    // MARK: - Shutdown

    @Test func shutdownClosesTheStreamsAndIgnoresLateEvents() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams()))
        let transport = MockSseStreamFactory()
        let provider = await start(network: network, transport: transport)
        let stream = try await connectedStream(transport)

        await provider.shutdown().value
        #expect(await eventually { stream.isEnded })
        stream.send(SseFixtures.refetchEvent())
        await pause(0.2)
        #expect(network.requests.count == 1)
    }
}
