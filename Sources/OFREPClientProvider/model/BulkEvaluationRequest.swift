import Foundation
import OpenFeature

struct BulkEvaluationRequest {
    var context: [String: Any] = [:]

    func asJSONData() throws -> Data {
        let body: [String: Any] = ["context": context]
        // JSONSerialization raises an uncatchable ObjC exception on invalid input (e.g. NaN, Infinity).
        guard JSONSerialization.isValidJSONObject(body) else {
            throw OpenFeatureError.invalidContextError
        }
        return try JSONSerialization.data(withJSONObject: body)
    }

    /// A nil context or empty targeting key is sent as-is: OFREP leaves it to the server to decide
    /// whether a flag needs one (it answers TARGETING_KEY_MISSING if so).
    static func convertEvaluationContext(context: EvaluationContext?) -> BulkEvaluationRequest {
        guard let context = context else {
            return BulkEvaluationRequest()
        }
        var json: [String: Any] = [:]
        if !context.getTargetingKey().isEmpty {
            json["targetingKey"] = context.getTargetingKey()
        }
        for key in context.keySet() {
            if let value = context.getValue(key: key) {
                json[key] = jsonValue(value)
            }
        }
        return BulkEvaluationRequest(context: json)
    }

    private static func jsonValue(_ value: Value) -> Any {
        switch value {
        case .boolean(let value): return value
        case .string(let value): return value
        case .integer(let value): return value
        case .double(let value): return value
        case .date(let value): return ISO8601DateFormatter().string(from: value)
        case .list(let value): return value.map(jsonValue)
        case .structure(let value): return value.mapValues(jsonValue)
        case .null: return NSNull()
        }
    }
}
