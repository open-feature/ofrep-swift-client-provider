import Foundation
import OpenFeature
#if os(iOS) || os(tvOS)
import UIKit
#elseif os(macOS)
import AppKit
#elseif os(watchOS)
import WatchKit
#endif

/// A background re-fetch of the flags.
struct RefreshRequest: Equatable {
    enum Kind {
        /// Poll timer tick; skipped while the SSE streams are connected.
        case poll
        /// App back in the foreground.
        case foreground
        /// SSE `refetchEvaluation` event, or a stream reconnect when `sseMetadata` is nil.
        case sseEvent
        /// Back from a long inactivity: unconditional reload.
        case resume
    }

    var kind: Kind
    var sseMetadata: SseRefetchMetadata?

    /// Without `If-None-Match`, to make sure the cache matches the server after an unknown time away.
    var isUnconditional: Bool { kind == .resume }

    /// Polls and foreground refreshes are dropped while a fetch runs; these run once it ends.
    var mustRun: Bool { kind == .sseEvent || kind == .resume }

    /// Merges two requests waiting to run into one: `self` is the newer one.
    func merged(with older: RefreshRequest?) -> RefreshRequest {
        guard let older = older else { return self }
        if kind == .resume || older.kind == .resume {
            return RefreshRequest(kind: .resume)
        }
        return RefreshRequest(kind: .sseEvent, sseMetadata: sseMetadata ?? older.sseMetadata)
    }
}

/// SSE change notifications
extension OfrepClientProvider {
    static let defaultInactivityDelay: TimeInterval = 120

    /// Posted when the app goes to the background; starts the SSE inactivity timer.
    static var backgroundNotification: Notification.Name? {
        #if os(iOS) || os(tvOS)
        return UIApplication.didEnterBackgroundNotification
        #elseif os(macOS)
        return NSApplication.didResignActiveNotification
        #elseif os(watchOS)
        return WKExtension.applicationDidEnterBackgroundNotification
        #else
        return nil
        #endif
    }

    // MARK: - Refresh

    /// Re-fetches the flags in the background. Only one refresh fetches at a time, and none during
    /// an initialize or context change: polls and foreground refreshes are then dropped, SSE ones wait.
    func refresh(_ request: RefreshRequest) async {
        let snapshot = locked { () -> (context: EvaluationContext?, generation: Int)? in
            guard isStarted else { return nil }
            if request.kind == .poll && (sseManager.isConnected || streamsSuspended) {
                return nil
            }
            guard !refreshInFlight, lifecycleFetches == 0 else {
                if request.mustRun {
                    pendingRefresh = request.merged(with: pendingRefresh)
                }
                return nil
            }
            refreshInFlight = true
            return (evaluationContext, generation)
        }
        guard let snapshot = snapshot else { return }

        await performRefresh(request, context: snapshot.context, generation: snapshot.generation)

        let next = locked { () -> RefreshRequest? in
            refreshInFlight = false
            return takePendingRefreshIfIdle()
        }
        if let next = next {
            await refresh(next)
        }
    }

    /// Must be called with the lock held.
    func takePendingRefreshIfIdle() -> RefreshRequest? {
        guard !refreshInFlight, lifecycleFetches == 0, let next = pendingRefresh else { return nil }
        pendingRefresh = nil
        return next
    }

    private func performRefresh(_ request: RefreshRequest, context: EvaluationContext?, generation: Int) async {
        do {
            switch try await evaluateFlags(context: context, generation: generation,
                                           unconditional: request.isUnconditional,
                                           sseMetadata: request.sseMetadata) {
            case .successWithChanges:
                recoverIfNeeded()
                statusTracker.send(.configurationChanged(nil))
            case .successNoChanges:
                recoverIfNeeded()
            case .rateLimited:
                markStaleIfReady()
                return
            case .outdated:
                return
            }
            syncEventStreams(generation: generation, force: false)
        } catch {
            markStaleIfReady()
        }
    }

    /// Merges the SSE events received within `sseRefetchDebounce` into one refresh.
    func scheduleSseRefresh(_ metadata: SseRefetchMetadata?) {
        let request = RefreshRequest(kind: .sseEvent, sseMetadata: metadata)
        let isFirst = locked { () -> Bool in
            guard isStarted else { return false }
            defer { debouncedSseRefresh = request.merged(with: debouncedSseRefresh) }
            return debouncedSseRefresh == nil
        }
        guard isFirst else { return }
        let delay = options.sseRefetchDebounce
        Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard let self = self else { return }
            let next = self.locked { () -> RefreshRequest? in
                defer { self.debouncedSseRefresh = nil }
                return self.debouncedSseRefresh
            }
            if let next = next {
                await self.refresh(next)
            }
        }
    }

    // MARK: - Streams

    /// Connects to the SSE streams of the current context's last response.
    /// - Parameter force: reopen the streams even if their URLs did not change.
    func syncEventStreams(generation: Int, force: Bool) {
        locked {
            guard generation == self.generation, isStarted, !streamsSuspended else { return }
            let urls = resolvedStreamURLs()
            if urls.isEmpty {
                sseManager.close()
            } else if force || Set(urls) != Set(sseManager.urls) {
                sseManager.connect(to: urls)
            }
        }
    }

    /// Must be called with the lock held.
    private func resolvedStreamURLs() -> [URL] {
        let baseURL = URL(string: options.endpoint)
        return (eventStreams ?? []).compactMap { $0.resolvedSseURL(baseURL: baseURL) }
    }

    /// Closes the streams and forgets them. Must be called with the lock held.
    func resetEventStreamState() {
        sseManager.close()
        inactivityTimer?.cancel()
        inactivityTimer = nil
        eventStreams = nil
        pendingRefresh = nil
        debouncedSseRefresh = nil
        backgroundedAt = nil
        streamsSuspended = false
    }

    // MARK: - Inactivity

    /// Client override, else the server's `inactivityDelaySec`, else 120 seconds. Must be called with the lock held.
    func effectiveInactivityDelay() -> TimeInterval {
        if let override = options.inactivityDelay, override > 0 {
            return override
        }
        let server = eventStreams?.first { $0.type == EventStream.sseType && ($0.inactivityDelaySec ?? 0) >= 1 }
        return server?.inactivityDelaySec.map(TimeInterval.init) ?? Self.defaultInactivityDelay
    }

    func handleBackground() {
        locked {
            inactivityTimer?.cancel()
            inactivityTimer = nil
            backgroundedAt = Date()
            guard sseManager.isActive else { return }
            let newTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
            newTimer.schedule(deadline: .now() + effectiveInactivityDelay())
            newTimer.setEventHandler { [weak self] in
                self?.suspendStreams()
            }
            newTimer.resume()
            inactivityTimer = newTimer
        }
    }

    /// Closes the streams after the inactivity delay; they reopen on the next foreground.
    func suspendStreams() {
        locked {
            guard isStarted, backgroundedAt != nil, sseManager.isActive else { return }
            sseManager.close()
            streamsSuspended = true
        }
    }

    /// Reconnects and reloads everything when the streams were closed, or are due to be, for inactivity.
    func handleForeground() async {
        let resume = locked { () -> (isResuming: Bool, generation: Int) in
            inactivityTimer?.cancel()
            inactivityTimer = nil
            let away = backgroundedAt.map { Date().timeIntervalSince($0) } ?? 0
            let isResuming = streamsSuspended || (sseManager.isActive && away >= effectiveInactivityDelay())
            backgroundedAt = nil
            streamsSuspended = false
            return (isResuming, generation)
        }
        if resume.isResuming {
            syncEventStreams(generation: resume.generation, force: true)
            await refresh(RefreshRequest(kind: .resume))
        } else {
            await refresh(RefreshRequest(kind: .foreground))
        }
    }
}
