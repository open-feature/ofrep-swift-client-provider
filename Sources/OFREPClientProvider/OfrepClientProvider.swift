import OpenFeature
import Foundation
import Combine
#if os(iOS) || os(tvOS)
import UIKit
#elseif os(macOS)
import AppKit
#elseif os(watchOS)
import WatchKit
#endif

struct Metadata: ProviderMetadata {
    var name: String? = "OFREP Swift Client provider"
}

public class OfrepClientProvider: FeatureProvider {
    let statusTracker = ProviderStatusTracker()
    let options: OfrepProviderOptions
    private let ofrepAPI: OfrepAPI
    let sseManager: SseManager

    // All mutable state below is guarded by `lock`: polling, lifecycle calls and
    // flag evaluations run on different threads.
    private let lock = NSLock()
    var evaluationContext: EvaluationContext?
    /// Incremented on every context change; results fetched for an older generation are dropped.
    var generation = 0
    /// nil until flags are loaded for the current context; a loaded cache may be empty.
    var inMemoryCache: [String: OfrepEvaluationResponseFlag]?
    /// ETag of the response `inMemoryCache` was built from; always updated together with it.
    private var etag: String?
    private var apiRetryAfter: Date?
    private var timer: DispatchSourceTimer?
    /// True while a background refresh (poll, foreground, SSE) is fetching.
    var refreshInFlight = false
    /// Number of initialize / context-change fetches still running; refreshes wait while any is.
    var lifecycleFetches = 0
    private var foregroundObserver: NSObjectProtocol?
    var backgroundObserver: NSObjectProtocol?
    /// Incremented by `shutdown`; an `initialize` started in an older session must not start polling or report status.
    var session = 0
    /// True between `initialize` and `shutdown`.
    var isStarted = false

    /// Streams advertised by the last bulk evaluation of the current context.
    var eventStreams: [EventStream]?
    /// A refresh that must not be dropped, waiting for the running fetch to end.
    var pendingRefresh: RefreshRequest?
    /// SSE refetch events merged during the debounce window.
    var debouncedSseRefresh: RefreshRequest?
    var backgroundedAt: Date?
    var inactivityTimer: DispatchSourceTimer?
    /// True once the streams were closed for inactivity; they reopen on the next foreground.
    var streamsSuspended = false

    /// Posted when the app returns to the foreground; triggers a re-fetch of the flags.
    static var foregroundNotification: Notification.Name? {
        #if os(iOS) || os(tvOS)
        return UIApplication.willEnterForegroundNotification
        #elseif os(macOS)
        return NSApplication.didBecomeActiveNotification
        #elseif os(watchOS)
        return WKExtension.applicationWillEnterForegroundNotification
        #else
        return nil
        #endif
    }

    public init(options: OfrepProviderOptions) {
        self.options = options
        self.ofrepAPI = OfrepAPI(networkingService: options.networkService ?? URLSession.shared, options: options)
        self.sseManager = SseManager(factory: options.sseStreamFactory, parser: options.sseEventParser)
        sseManager.onRefetch = { [weak self] metadata in
            self?.scheduleSseRefresh(metadata)
        }
    }

    public var hooks: [any Hook] = []
    public var metadata: ProviderMetadata = Metadata()

    public var status: ProviderStatus { statusTracker.status }

    public func observe() -> AnyPublisher<ProviderEvent, Never> {
        return statusTracker.observe()
    }

    deinit {
        timer?.cancel()
        inactivityTimer?.cancel()
        [foregroundObserver, backgroundObserver].compactMap { $0 }.forEach(NotificationCenter.default.removeObserver)
    }

    public func initialize(initialContext: (any EvaluationContext)?) -> Future<Void, Never> {
        Future { promise in
            // Claim the generation synchronously: the SDK serializes lifecycle calls, but not the Tasks they start.
            let generation = self.beginContext(initialContext)
            let session = self.locked { () -> Int in
                self.isStarted = true
                return self.session
            }
            Task {
                var isFatal = false
                do {
                    switch try await self.evaluateFlags(context: initialContext, generation: generation) {
                    case .successWithChanges, .successNoChanges:
                        self.statusTracker.send(.ready(nil))
                        self.syncEventStreams(generation: generation, force: true)
                    case .rateLimited:
                        self.statusTracker.send(.error(ProviderEventDetails(
                            message: "rate limited by the OFREP API", errorCode: .general)))
                    case .outdated:
                        break // a context change or shutdown superseded this call
                    }
                } catch {
                    let details = Self.eventDetails(for: error)
                    isFatal = details.errorCode == .providerFatal
                    self.statusTracker.send(.error(details))
                }
                self.endContext()
                // Keep refreshing even after a non-fatal failure so the provider can recover on its own.
                if !isFatal {
                    self.observeAppLifecycle(session: session)
                    if self.options.pollInterval > 0 {
                        self.startPolling(pollInterval: self.options.pollInterval, session: session)
                    }
                }
                promise(.success(()))
            }
        }
    }

    /// Called by the SDK when this provider is replaced or the API is shut down.
    public func shutdown() -> Future<Void, Never> {
        Future { promise in
            let (timer, observers) = self.locked { () -> (DispatchSourceTimer?, [NSObjectProtocol?]) in
                defer {
                    self.timer = nil
                    self.foregroundObserver = nil
                    self.backgroundObserver = nil
                }
                self.session += 1
                self.generation += 1 // results of fetches still in flight are dropped as outdated
                self.isStarted = false
                self.evaluationContext = nil
                self.inMemoryCache = nil
                self.etag = nil
                self.resetEventStreamState()
                return (self.timer, [self.foregroundObserver, self.backgroundObserver])
            }
            timer?.cancel()
            observers.compactMap { $0 }.forEach(NotificationCenter.default.removeObserver)
            self.statusTracker.reset()
            promise(.success(()))
        }
    }

    public func onContextSet(oldContext: (any EvaluationContext)?,
                             newContext: any EvaluationContext) -> Future<Void, Never> {
        Future { promise in
            let generation = self.beginContext(newContext)
            self.sseManager.close()
            self.statusTracker.send(.reconciling(nil))
            Task {
                if let event = await self.reconcile(context: newContext, generation: generation) {
                    self.statusTracker.send(event)
                }
                self.endContext()
                promise(.success(()))
            }
        }
    }

    /// Fetches flags for a new context. Returns the event to emit, or nil if a newer context superseded it.
    private func reconcile(context: EvaluationContext, generation: Int) async -> ProviderEvent? {
        let failure: ProviderEventDetails
        do {
            switch try await evaluateFlags(context: context, generation: generation) {
            case .successWithChanges, .successNoChanges:
                syncEventStreams(generation: generation, force: true)
                return .contextChanged(nil)
            case .outdated:
                return nil
            case .rateLimited:
                failure = ProviderEventDetails(message: "rate limited by the OFREP API", errorCode: .general)
            }
        } catch {
            failure = Self.eventDetails(for: error)
        }
        // Never serve the previous context's flags for the new one. Polling reloads them and emits .ready.
        let isCurrent = locked { () -> Bool in
            guard generation == self.generation else { return false }
            inMemoryCache = nil
            etag = nil
            eventStreams = nil
            return true
        }
        return isCurrent ? .error(failure) : nil
    }

    private func beginContext(_ context: EvaluationContext?) -> Int {
        locked {
            evaluationContext = context
            generation += 1
            lifecycleFetches += 1
            return generation
        }
    }

    private func endContext() {
        let next = locked { () -> RefreshRequest? in
            lifecycleFetches -= 1
            return takePendingRefreshIfIdle()
        }
        if let next = next {
            Task { await self.refresh(next) }
        }
    }

    private static func eventDetails(for error: Error) -> ProviderEventDetails {
        switch error {
        case let error as OpenFeatureError:
            // OpenFeatureError has no localizedDescription of its own; its description is the readable one.
            return ProviderEventDetails(message: error.description, errorCode: error.errorCode())
        case OfrepError.apiUnauthorizedError, OfrepError.forbiddenError:
            return ProviderEventDetails(message: error.localizedDescription, errorCode: .providerFatal)
        default:
            return ProviderEventDetails(message: error.localizedDescription, errorCode: .general)
        }
    }

    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    func evaluateFlags(context: EvaluationContext?, generation: Int, unconditional: Bool = false,
                       sseMetadata: SseRefetchMetadata? = nil) async throws -> BulkEvaluationStatus {
        do {
            return try await fetchFlags(context: context, generation: generation,
                                        unconditional: unconditional, sseMetadata: sseMetadata)
        } catch {
            guard locked({ generation == self.generation }) else { return .outdated }
            throw error
        }
    }

    /// - Parameters:
    ///   - unconditional: drops `If-None-Match`, to reload everything after a long inactivity.
    ///   - sseMetadata: set only when an SSE event triggered the fetch.
    private func fetchFlags(context: EvaluationContext?, generation: Int, unconditional: Bool,
                            sseMetadata: SseRefetchMetadata?) async throws -> BulkEvaluationStatus {
        let current = locked { () -> (retryAfter: Date?, etag: String?)? in
            generation == self.generation ? (apiRetryAfter, etag) : nil
        }
        guard let current = current else { return .outdated }
        let (retryAfter, currentETag) = (current.retryAfter, unconditional ? nil : current.etag)
        if let retryAfter = retryAfter, retryAfter > Date() {
            return .rateLimited // don't call the API before the Retry-After date of a previous 429
        }

        let result: (OfrepEvaluationResponse, HTTPURLResponse)
        do {
            result = try await ofrepAPI.postBulkEvaluateFlags(
                context: context, etag: currentETag, sseMetadata: sseMetadata)
        } catch OfrepError.apiTooManyRequestsError(let response) {
            locked { apiRetryAfter = Self.getRetryAfterDate(from: response) }
            throw OfrepError.apiTooManyRequestsError(response: response)
        }
        let (evaluationResponse, httpResponse) = result

        if httpResponse.statusCode == 304 {
            return locked { generation == self.generation } ? .successNoChanges : .outdated
        }
        if evaluationResponse.isError() {
            throw Self.bulkError(for: evaluationResponse)
        }

        let newCache = Dictionary(
            evaluationResponse.flags.compactMap { flag in flag.key.map { ($0, flag) } },
            uniquingKeysWith: { _, last in last })
        let newETag = httpResponse.value(forHTTPHeaderField: "ETag").flatMap { $0.isEmpty ? nil : $0 }
        return locked {
            guard generation == self.generation else { return .outdated }
            etag = newETag
            eventStreams = evaluationResponse.eventStreams
            guard newCache != inMemoryCache else { return .successNoChanges }
            inMemoryCache = newCache
            return .successWithChanges
        }
    }

}

// MARK: - Errors and background refresh

extension OfrepClientProvider {
    private static func bulkError(for response: OfrepEvaluationResponse) -> OpenFeatureError {
        switch response.errorCode {
        case .providerNotReady:
            return .providerNotReadyError
        case .parseError:
            return .parseError(message: response.errorDetails ?? "impossible to parse")
        case .targetingKeyMissing:
            return .targetingKeyMissingError
        case .invalidContext:
            return .invalidContextError
        default:
            return .generalError(message: response.errorDetails ?? "the OFREP API returned an error")
        }
    }

    static func getRetryAfterDate(from response: HTTPURLResponse) -> Date? {
        // value(forHTTPHeaderField:) is case-insensitive; HTTP/2 servers send `retry-after`.
        guard let retryAfterValue = response.value(forHTTPHeaderField: "Retry-After") else {
            return nil
        }

        // Try to parse Retry-After as an interval in seconds
        if let retryAfterInterval = TimeInterval(retryAfterValue) {
            return Date().addingTimeInterval(retryAfterInterval)
        }

        // Try to parse Retry-After as an HTTP-date
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "E, dd MMM yyyy HH:mm:ss z"  // Common HTTP-date format
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = TimeZone(secondsFromGMT: 0)

        return dateFormatter.date(from: retryAfterValue)
    }

    private func startPolling(pollInterval: TimeInterval, session: Int) {
        // Created and resumed under the lock: a shutdown can't slip in between,
        // and a suspended source must never be released.
        let previous = locked { () -> DispatchSourceTimer? in
            guard session == self.session else { return nil }
            let newTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
            // The first tick is one interval out: the flags were just fetched.
            newTimer.schedule(deadline: .now() + pollInterval, repeating: pollInterval, leeway: .milliseconds(100))
            newTimer.setEventHandler { [weak self] in
                guard let self = self else { return }
                Task { await self.refresh(RefreshRequest(kind: .poll)) }
            }
            newTimer.resume()
            defer { timer = newTimer }
            return timer
        }
        previous?.cancel()
    }

    /// Re-fetches on foreground and closes the SSE streams after a long time in the background.
    private func observeAppLifecycle(session: Int) {
        guard let name = Self.foregroundNotification else { return }
        guard locked({ foregroundObserver == nil }) else { return }
        // Registered outside the lock; if a concurrent call won the race or shutdown ran, drop this one.
        let center = NotificationCenter.default
        let foreground = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
            guard let self = self else { return }
            Task { await self.handleForeground() }
        }
        let background = Self.backgroundNotification.map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.handleBackground()
            }
        }
        let isRejected = locked { () -> Bool in
            guard foregroundObserver == nil, session == self.session else { return true }
            foregroundObserver = foreground
            backgroundObserver = background
            return false
        }
        if isRejected {
            [foreground, background].compactMap { $0 }.forEach(center.removeObserver)
        }
    }

    /// Cached flags are still served while a refresh can't happen; they may just be out of date.
    func markStaleIfReady() {
        if status == .ready {
            statusTracker.send(.stale(nil))
        }
    }

    func recoverIfNeeded() {
        if status == .stale || status == .error {
            statusTracker.send(.ready(nil))
        }
    }
}
