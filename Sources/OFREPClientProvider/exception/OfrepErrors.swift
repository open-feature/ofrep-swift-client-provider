import Foundation

enum OfrepError: Error {
    case httpResponseCastError
    case unmarshallError(error: Error)
    case apiUnauthorizedError(response: HTTPURLResponse)
    case forbiddenError(response: HTTPURLResponse)
    case apiTooManyRequestsError(response: HTTPURLResponse)
    case unexpectedResponseError(response: HTTPURLResponse)
}

extension OfrepError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .httpResponseCastError:
            return "the OFREP API did not return an HTTP response"
        case .unmarshallError(let error):
            return "impossible to decode the OFREP API response: \(error.localizedDescription)"
        case .apiUnauthorizedError:
            return "the OFREP API returned 401 Unauthorized, check the provider's credentials"
        case .forbiddenError:
            return "the OFREP API returned 403 Forbidden, check the provider's credentials"
        case .apiTooManyRequestsError:
            return "the OFREP API returned 429 Too Many Requests"
        case .unexpectedResponseError(let response):
            return "the OFREP API returned an unexpected HTTP status \(response.statusCode)"
        }
    }
}
