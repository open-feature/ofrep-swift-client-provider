import Foundation

struct EvaluationStore {
    let storage: CacheStorage
    let ttl: TimeInterval

    /// An entry in another format version, or past its TTL, is removed.
    func load(key: String) -> PersistedEvaluation? {
        guard let data = storage.load(key: key) else { return nil }
        guard let entry = try? JSONDecoder().decode(PersistedEvaluation.self, from: data),
              entry.version == PersistedEvaluation.currentVersion,
              entry.cacheKeyHash == key,
              entry.writtenAt.addingTimeInterval(ttl) > Date() else {
            storage.remove(key: key)
            return nil
        }
        return entry
    }

    /// A failed write keeps the previous entry; the fresh values still live in memory.
    func save(_ entry: PersistedEvaluation) {
        guard let data = try? JSONEncoder().encode(entry) else { return }
        storage.save(key: entry.cacheKeyHash, data: data)
    }

    func remove(key: String) {
        storage.remove(key: key)
    }
}
