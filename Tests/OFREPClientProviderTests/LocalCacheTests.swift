import XCTest
import Foundation
import OpenFeature
@testable import OFREPClientProvider

private typealias Reply = ScriptedNetworkingService.Reply

class LocalCacheTests: XCTestCase {
    /// Shared by every provider of a test, to stand in for storage that outlives an app launch.
    private var storage: InMemoryCacheStorage!
    private let context = ImmutableContext(targetingKey: "user-1")

    override func setUp() {
        super.setUp()
        storage = InMemoryCacheStorage()
    }

    private func makeProvider(_ network: NetworkingService, ttl: TimeInterval = 3600,
                              pollInterval: TimeInterval = 0) -> OfrepClientProvider {
        OfrepClientProvider(options: OfrepProviderOptions(
            endpoint: "http://localhost:1031/", pollInterval: pollInterval, networkService: network,
            cacheStorage: storage, cacheTTL: ttl))
    }

    private static func reply(_ variant: String, delay: TimeInterval = 0) -> Reply {
        ScriptedNetworkingService.flags(variant: variant, etag: "\"\(variant)\"", delay: delay)
    }

    private func seedCache() async {
        let network = ScriptedNetworkingService { _, _ in Self.reply("seeded") }
        let provider = makeProvider(network)
        await OpenFeatureAPI().setProviderAndWait(provider: provider, initialContext: context)
    }

    /// The stored bytes for a context, after every queued storage call has run.
    private func stored(for context: EvaluationContext) -> Data? {
        OfrepClientProvider.storageQueue.sync {}
        let key = OfrepProviderOptions(endpoint: "http://localhost:1031/").cacheKeyHash(for: context)
        return storage.load(key: key)
    }

    private func evaluate(_ provider: OfrepClientProvider) throws -> ProviderEvaluation<Bool> {
        try provider.getBooleanEvaluation(key: "my-flag", defaultValue: false, context: nil)
    }

    func testInitIsStaleFromCacheThenReadyFromNetwork() async throws {
        await seedCache()
        let network = ScriptedNetworkingService { _, _ in Self.reply("fresh", delay: 0.5) }
        let provider = makeProvider(network)
        let events = EventRecorder(provider.observe())
        let api = OpenFeatureAPI()
        let context = self.context
        let setup = Task { await api.setProviderAndWait(provider: provider, initialContext: context) }

        await waitUntil { provider.status == .stale }
        XCTAssertEqual(try evaluate(provider).variant, "seeded")
        XCTAssertEqual(try evaluate(provider).reason, Reason.cached.rawValue)

        await setup.value
        await waitUntil { events.kinds.count >= 2 }
        XCTAssertEqual(events.kinds, ["stale", "ready"])
        XCTAssertEqual(try evaluate(provider).variant, "fresh")
        XCTAssertEqual(try evaluate(provider).reason, "STATIC")
        XCTAssertEqual(network.requests.first?.value(forHTTPHeaderField: "If-None-Match"), "\"seeded\"")
    }

    func testNotModifiedConfirmsCachedFlags() async throws {
        await seedCache()
        let provider = makeProvider(ScriptedNetworkingService { _, _ in Reply(status: 304) })
        await OpenFeatureAPI().setProviderAndWait(provider: provider, initialContext: context)

        XCTAssertEqual(provider.status, .ready)
        XCTAssertEqual(try evaluate(provider).variant, "seeded")
        XCTAssertEqual(try evaluate(provider).reason, "STATIC")
    }

    func testNotModifiedAfterRestoreConnectsStoredEventStreams() async {
        let first = OfrepProviderOptions(
            endpoint: SseFixtures.endpoint,
            networkService: RecordingNetworkingService(body: SseFixtures.body(streams: SseFixtures.sseStreams())),
            cacheStorage: storage)
        await OpenFeatureAPI().setProviderAndWait(provider: OfrepClientProvider(options: first), initialContext: context)

        // A 304 has no body: the stream URLs can only come from the stored entry.
        let transport = MockSseStreamFactory()
        var second = OfrepProviderOptions(
            endpoint: SseFixtures.endpoint,
            networkService: RecordingNetworkingService { _, _ in .init(status: 304, body: "") },
            cacheStorage: storage)
        second.sseStreamFactory = transport
        let provider = OfrepClientProvider(options: second)
        let api = OpenFeatureAPI() // kept alive: releasing the provider closes its streams
        await api.setProviderAndWait(provider: provider, initialContext: context)

        XCTAssertEqual(provider.status, .ready)
        XCTAssertEqual(transport.openStreams.map(\.url.absoluteString), [SseFixtures.streamURL])
    }

    func testFailedInitIsErrorWithCachedFlagsReadable() async throws {
        await seedCache()
        let provider = makeProvider(ScriptedNetworkingService { _, _ in Reply(status: 500) })
        await OpenFeatureAPI().setProviderAndWait(provider: provider, initialContext: context)

        XCTAssertEqual(provider.status, .error)
        XCTAssertEqual(try evaluate(provider).reason, Reason.cached.rawValue)
    }

    func testAuthErrorAtInitIsFatal() async {
        await seedCache()
        let provider = makeProvider(ScriptedNetworkingService { _, _ in Reply(status: 401) })
        await OpenFeatureAPI().setProviderAndWait(provider: provider, initialContext: context)

        XCTAssertEqual(provider.status, .fatal)
    }

    func testEntryForAnotherKeyIsNotServedAndIsKept() async {
        await seedCache()
        let provider = makeProvider(ScriptedNetworkingService { _, _ in Reply(status: 500) })
        let events = EventRecorder(provider.observe())
        await OpenFeatureAPI().setProviderAndWait(provider: provider,
                                                  initialContext: ImmutableContext(targetingKey: "user-2"))

        await waitUntil { !events.kinds.isEmpty }
        XCTAssertEqual(events.kinds, ["error"])
        XCTAssertThrowsError(try evaluate(provider))
        XCTAssertNotNil(stored(for: context), "a provider for another key must not delete this entry")
    }

    func testDisabledCacheNeitherReadsNorWritesStorage() async {
        await seedCache()
        let provider = OfrepClientProvider(options: OfrepProviderOptions(
            endpoint: "http://localhost:1031/", networkService: ScriptedNetworkingService { _, _ in Reply(status: 500) },
            cacheEnabled: false, cacheStorage: storage))
        await OpenFeatureAPI().setProviderAndWait(provider: provider, initialContext: context)
        XCTAssertThrowsError(try evaluate(provider), "the seeded entry must not be read")

        let writer = OfrepClientProvider(options: OfrepProviderOptions(
            endpoint: "http://localhost:1031/", networkService: ScriptedNetworkingService { _, _ in Self.reply("fresh") },
            cacheEnabled: false, cacheStorage: storage))
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: writer, initialContext: context)
        await api.setEvaluationContextAndWait(evaluationContext: ImmutableContext(targetingKey: "user-2"))
        XCTAssertNotNil(stored(for: context), "the seeded entry must be neither overwritten nor removed")
        XCTAssertNil(stored(for: ImmutableContext(targetingKey: "user-2")))
    }

    func testExpiredEntryIsNotServed() async {
        await seedCache()
        let provider = makeProvider(ScriptedNetworkingService { _, _ in Reply(status: 500) }, ttl: -1)
        await OpenFeatureAPI().setProviderAndWait(provider: provider, initialContext: context)

        XCTAssertThrowsError(try evaluate(provider))
    }

    func testDefaultStorageIsNotSharedBetweenProviders() async {
        await seedCache()
        let provider = OfrepClientProvider(options: OfrepProviderOptions(
            endpoint: "http://localhost:1031/", networkService: ScriptedNetworkingService { _, _ in Reply(status: 500) }))
        await OpenFeatureAPI().setProviderAndWait(provider: provider, initialContext: context)

        XCTAssertThrowsError(try evaluate(provider))
    }

    func testContextChangeToAnotherKeyDropsFlagsRightAway() async {
        let network = ScriptedNetworkingService { key, _ in key == "user-2" ? Reply(status: 500) : Self.reply("seeded") }
        let provider = makeProvider(network)
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: provider, initialContext: context)
        await api.setEvaluationContextAndWait(evaluationContext: ImmutableContext(targetingKey: "user-2"))

        XCTAssertEqual(provider.status, .error)
        XCTAssertThrowsError(try evaluate(provider))
        XCTAssertNil(stored(for: context))
    }

    func testFailedContextChangeWithSameKeyDropsFlags() async throws {
        let network = ScriptedNetworkingService { _, call in call == 0 ? Self.reply("seeded") : Reply(status: 500) }
        let provider = makeProvider(network)
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: provider, initialContext: context)
        await api.setEvaluationContextAndWait(evaluationContext: ImmutableContext(
            targetingKey: "user-1", structure: ImmutableStructure(attributes: ["plan": .string("pro")])))

        // The previous context's flags are never served for the new one, even under the same cache key.
        XCTAssertEqual(provider.status, .error)
        XCTAssertThrowsError(try evaluate(provider))
    }

    func testFailedRefreshIsStaleUntilRecovered() async {
        let network = ScriptedNetworkingService { _, call in (1...3).contains(call) ? Reply(status: 500) : Self.reply("a") }
        let provider = makeProvider(network, pollInterval: 0.1)
        let events = EventRecorder(provider.observe())
        await OpenFeatureAPI().setProviderAndWait(provider: provider, initialContext: context)

        await waitUntil { events.kinds.count >= 3 }
        try? await Task.sleep(nanoseconds: 200_000_000) // let more polls land
        XCTAssertEqual(events.kinds, ["ready", "stale", "ready"])
    }

    func testContextChangeWithSameKeyDropsETag() async {
        let network = ScriptedNetworkingService { _, _ in Self.reply("a") }
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: makeProvider(network), initialContext: context)
        await api.setEvaluationContextAndWait(evaluationContext: ImmutableContext(
            targetingKey: "user-1", structure: ImmutableStructure(attributes: ["plan": .string("pro")])))

        XCTAssertEqual(network.requests.count, 2)
        XCTAssertNil(network.requests.last?.value(forHTTPHeaderField: "If-None-Match"))
    }

    func testCacheKeyUsesKnownAuthHeadersInAnyOrderOrCase() {
        func key(_ headers: [String: String]) -> String {
            OfrepProviderOptions(endpoint: "http://localhost:1031/", headers: headers).cacheKeyHash(for: context)
        }
        let base = key(["Authorization": "Bearer t", "X-API-Key": "k", "Accept": "json"])
        XCTAssertEqual(base, key(["x-api-key": "k", "authorization": "Bearer t"]), "case, order and other headers don't matter")
        XCTAssertNotEqual(base, key(["Authorization": "Bearer t", "X-API-Key": "other"]))
        XCTAssertNotEqual(key([:]), key(["x-access-token": "t"]))
        XCTAssertEqual(OfrepProviderOptions.deriveAuthCredential(nil), "[]")
    }

    func testDefaultCacheKeyIsInjective() {
        func key(_ url: String, _ auth: String?, _ targetingKey: String?) -> String {
            OfrepProviderOptions.defaultCacheKey(
                CacheKeyInput(url: url, auth: auth, targetingKey: targetingKey, context: nil))
        }
        XCTAssertNotEqual(key("a", "b:c", "d"), key("a", "b", "c:d"))
        XCTAssertNotEqual(key("a", nil, "b"), key("a", "", "b"))
    }
}
