import Foundation

/// Opaque bytes, so implementations need no knowledge of OFREP. `key` is a hex cache-key hash, so several
/// providers or users can share one backend. Calls come from one serial queue per provider, never under its lock.
public protocol CacheStorage: AnyObject {
    func load(key: String) -> Data?
    func save(key: String, data: Data)
    func remove(key: String)
}

public final class InMemoryCacheStorage: CacheStorage {
    private let lock = NSLock()
    private var entries: [String: Data] = [:]

    public init() {}

    public func load(key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    public func save(key: String, data: Data) {
        lock.lock()
        defer { lock.unlock() }
        entries[key] = data
    }

    public func remove(key: String) {
        lock.lock()
        defer { lock.unlock() }
        entries[key] = nil
    }
}
