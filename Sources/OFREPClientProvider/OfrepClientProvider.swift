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
    private let statusTracker = ProviderStatusTracker()
    private var options: OfrepProviderOptions
    private let ofrepAPI: OfrepAPI

    // All mutable state below is guarded by `lock`: polling, lifecycle calls and
    // flag evaluations run on different threads.
    private let lock = NSLock()
    private var evaluationContext: EvaluationContext?
    /// Incremented on every context change; results fetched for an older generation are dropped.
    private var generation = 0
    /// nil until flags are loaded for the current context; a loaded cache may be empty.
    private var inMemoryCache: [String: OfrepEvaluationResponseFlag]?
    /// ETag of the response `inMemoryCache` was built from; always updated together with it.
    private var etag: String?
    private var apiRetryAfter: Date?
    private var timer: DispatchSourceTimer?
    private var pollInFlight = false
    /// Number of initialize / context-change fetches still running; polls are skipped while any is.
    private var lifecycleFetches = 0
    private var foregroundObserver: NSObjectProtocol?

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
    }

    public var hooks: [any Hook] = []
    public var metadata: ProviderMetadata = Metadata()

    public var status: ProviderStatus { statusTracker.status }

    public func observe() -> AnyPublisher<ProviderEvent, Never> {
        return statusTracker.observe()
    }

    deinit {
        timer?.cancel()
        if let observer = foregroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func initialize(initialContext: (any EvaluationContext)?) -> Future<Void, Never> {
        Future { promise in
            // Claim the generation synchronously: the SDK serializes lifecycle calls, but not the Tasks they start.
            let generation = self.beginContext(initialContext)
            Task {
                var isFatal = false
                do {
                    switch try await self.evaluateFlags(context: initialContext, generation: generation) {
                    case .successWithChanges, .successNoChanges:
                        self.statusTracker.send(.ready(nil))
                    case .rateLimited:
                        self.statusTracker.send(.error(ProviderEventDetails(
                            message: "rate limited by the OFREP API", errorCode: .general)))
                    case .outdated:
                        break // a context change superseded this call and reports its own status
                    }
                } catch {
                    let details = Self.eventDetails(for: error)
                    isFatal = details.errorCode == .providerFatal
                    self.statusTracker.send(.error(details))
                }
                self.endContext()
                // Keep refreshing even after a non-fatal failure so the provider can recover on its own.
                if !isFatal {
                    self.observeForeground()
                    if self.options.pollInterval > 0 {
                        self.startPolling(pollInterval: self.options.pollInterval)
                    }
                }
                promise(.success(()))
            }
        }
    }

    public func onContextSet(oldContext: (any EvaluationContext)?,
                             newContext: any EvaluationContext) -> Future<Void, Never> {
        Future { promise in
            let generation = self.beginContext(newContext)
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
        locked { lifecycleFetches -= 1 }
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

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    public func getBooleanEvaluation(key: String, defaultValue: Bool,
                                     context: EvaluationContext?) throws -> ProviderEvaluation<Bool> {
        let flagCached = try genericEvaluation(key: key)
        guard let value = flagCached.value?.asBoolean() else {
            throw OpenFeatureError.typeMismatchError
        }
        return ProviderEvaluation<Bool>(
            value: value,
            flagMetadata: flagCached.flagMetadata ?? [:],
            variant: flagCached.variant,
            reason: flagCached.reason)
    }

    public func getStringEvaluation(key: String, defaultValue: String,
                                    context: EvaluationContext?) throws -> ProviderEvaluation<String> {
        let flagCached = try genericEvaluation(key: key)
        guard let value = flagCached.value?.asString() else {
            throw OpenFeatureError.typeMismatchError
        }
        return ProviderEvaluation<String>(
            value: value,
            flagMetadata: flagCached.flagMetadata ?? [:],
            variant: flagCached.variant,
            reason: flagCached.reason)
    }

    public func getIntegerEvaluation(key: String, defaultValue: Int64,
                                     context: EvaluationContext?) throws -> ProviderEvaluation<Int64> {
        let flagCached = try genericEvaluation(key: key)
        guard let value = flagCached.value?.asInteger() else {
            throw OpenFeatureError.typeMismatchError
        }
        return ProviderEvaluation<Int64>(
            value: Int64(value),
            flagMetadata: flagCached.flagMetadata ?? [:],
            variant: flagCached.variant,
            reason: flagCached.reason)
    }

    public func getDoubleEvaluation(key: String, defaultValue: Double,
                                    context: EvaluationContext?) throws -> ProviderEvaluation<Double> {
        let flagCached = try genericEvaluation(key: key)
        guard let value = flagCached.value?.asDouble() else {
            throw OpenFeatureError.typeMismatchError
        }
        return ProviderEvaluation<Double>(
            value: value,
            flagMetadata: flagCached.flagMetadata ?? [:],
            variant: flagCached.variant,
            reason: flagCached.reason)
    }

    public func getObjectEvaluation(key: String, defaultValue: Value,
                                    context: EvaluationContext?) throws -> ProviderEvaluation<Value> {
        let flagCached = try genericEvaluation(key: key)
        guard let value = flagCached.value, value.asObject() != nil || value.asArray() != nil else {
            throw OpenFeatureError.typeMismatchError
        }
        return ProviderEvaluation<Value>(
            value: value.toValue(),
            flagMetadata: flagCached.flagMetadata ?? [:],
            variant: flagCached.variant,
            reason: flagCached.reason)
    }

    private func genericEvaluation(key: String) throws -> OfrepEvaluationResponseFlag {
        guard let cache = locked({ inMemoryCache }) else {
            throw OpenFeatureError.providerNotReadyError
        }
        guard let flagCached = cache[key] else {
            throw OpenFeatureError.flagNotFoundError(key: key)
        }

        if flagCached.isError() {
            switch flagCached.errorCode {
            case .flagNotFound:
                throw OpenFeatureError.flagNotFoundError(key: key)
            case .invalidContext:
                throw OpenFeatureError.invalidContextError
            case .parseError:
                throw OpenFeatureError.parseError(message: flagCached.errorDetails ?? "parse error")
            case .providerNotReady:
                throw OpenFeatureError.providerNotReadyError
            case .targetingKeyMissing:
                throw OpenFeatureError.targetingKeyMissingError
            case .typeMismatch:
                throw OpenFeatureError.typeMismatchError
            default:
                throw OpenFeatureError.generalError(message: flagCached.errorDetails ?? "general error")
            }
        }
        return flagCached
    }

    private func evaluateFlags(context: EvaluationContext?, generation: Int) async throws -> BulkEvaluationStatus {
        let (retryAfter, currentETag) = locked {
            (apiRetryAfter, generation == self.generation ? etag : nil)
        }
        if let retryAfter = retryAfter, retryAfter > Date() {
            return .rateLimited // don't call the API before the Retry-After date of a previous 429
        }

        let result: (OfrepEvaluationResponse, HTTPURLResponse)
        do {
            result = try await ofrepAPI.postBulkEvaluateFlags(context: context, etag: currentETag)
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
            guard newCache != inMemoryCache else { return .successNoChanges }
            inMemoryCache = newCache
            return .successWithChanges
        }
    }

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

    private func startPolling(pollInterval: TimeInterval) {
        let newTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
        // The first tick is one interval out: the flags were just fetched.
        newTimer.schedule(deadline: .now() + pollInterval, repeating: pollInterval, leeway: .milliseconds(100))
        newTimer.setEventHandler { [weak self] in
            guard let self = self else { return }
            Task { await self.poll() }
        }
        let previous = locked { () -> DispatchSourceTimer? in
            defer { timer = newTimer }
            return timer
        }
        previous?.cancel()
        newTimer.resume()
    }

    private func observeForeground() {
        guard let name = Self.foregroundNotification else { return }
        guard locked({ foregroundObserver == nil }) else { return }
        // Registered outside the lock; if a concurrent call won the race, drop this one.
        let observer = NotificationCenter.default.addObserver(
            forName: name, object: nil, queue: nil) { [weak self] _ in
            guard let self = self else { return }
            Task { await self.poll() }
        }
        let isDuplicate = locked { () -> Bool in
            guard foregroundObserver == nil else { return true }
            foregroundObserver = observer
            return false
        }
        if isDuplicate {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func poll() async {
        // Skip the tick if the previous poll is still running, so results can't land out of order.
        let snapshot = locked { () -> (context: EvaluationContext?, generation: Int)? in
            // If there is already an in-flight initialize / context change, return and do not refetch/poll.
            guard !pollInFlight, lifecycleFetches == 0 else { return nil }
            pollInFlight = true
            return (evaluationContext, generation)
        }
        guard let snapshot = snapshot else { return }
        defer { locked { pollInFlight = false } }

        do {
            switch try await evaluateFlags(context: snapshot.context, generation: snapshot.generation) {
            case .successWithChanges:
                recoverIfNeeded()
                statusTracker.send(.configurationChanged(nil))
            case .successNoChanges:
                recoverIfNeeded()
            case .rateLimited, .outdated:
                break
            }
        } catch {
            // Cached flags are still served, they may just be out of date.
            if status == .ready {
                statusTracker.send(.stale(nil))
            }
        }
    }

    private func recoverIfNeeded() {
        if status == .stale || status == .error {
            statusTracker.send(.ready(nil))
        }
    }
}
