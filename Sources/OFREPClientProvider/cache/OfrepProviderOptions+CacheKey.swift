import CryptoKit
import Foundation
import OpenFeature

/// Inputs to a cache-key generator. The provider hashes whatever the generator returns.
public struct CacheKeyInput {
    public let url: String
    /// The auth credential from `deriveAuthCredential`: the known auth headers as a JSON array.
    public let auth: String?
    public let targetingKey: String?
    public let context: EvaluationContext?
}

extension OfrepProviderOptions {
    func cacheKeyHash(for context: EvaluationContext?) -> String {
        let input = CacheKeyInput(
            url: endpoint,
            auth: Self.deriveAuthCredential(headers),
            targetingKey: context?.getTargetingKey(),
            context: context)
        let material = cacheKeyGenerator(input)
        return SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Header names treated as auth credentials, matched case-insensitively.
    static let authHeaderNames: Set = ["authorization", "api-key", "x-api-key", "x-auth-token", "x-access-token"]

    /// The known auth headers as `[name, value]` pairs, names lowercased and sorted; `[]` when there are none.
    /// A rotating token changes the key on every rotation; drop `auth` in a custom generator if that's unwanted.
    public static func deriveAuthCredential(_ headers: [String: String]?) -> String {
        let pairs = (headers ?? [:])
            .map { [$0.key.lowercased(), $0.value] }
            .filter { authHeaderNames.contains($0[0]) }
            .sorted { ($0[0], $0[1]) < ($1[0], $1[1]) }
        let json = try? JSONEncoder().encode(pairs)
        return String(decoding: json ?? Data(), as: UTF8.self)
    }

    /// A JSON array keeps field boundaries unambiguous and a missing value distinct from an empty one.
    /// A custom generator can call this and append its own fields.
    public static func defaultCacheKey(_ input: CacheKeyInput) -> String {
        let json = try? JSONEncoder().encode([input.url, input.auth, input.targetingKey])
        return String(decoding: json ?? Data(), as: UTF8.self)
    }
}
