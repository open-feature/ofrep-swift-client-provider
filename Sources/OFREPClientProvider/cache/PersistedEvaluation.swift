import Foundation

/// `data` keeps the OFREP wire format.
struct PersistedEvaluation: Codable {
    static let currentVersion = 1

    var version = currentVersion
    let cacheKeyHash: String
    let etag: String?
    let writtenAt: Date
    let data: EvaluationResponseDTO
}
