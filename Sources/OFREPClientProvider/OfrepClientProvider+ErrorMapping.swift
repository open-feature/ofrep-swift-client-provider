import Foundation
import OpenFeature

// Maps OFREP API errors and responses to OpenFeature errors and provider events.
extension OfrepClientProvider {
    static func eventDetails(for error: Error) -> ProviderEventDetails {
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

    static func bulkError(for response: OfrepEvaluationResponse) -> OpenFeatureError {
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
}
