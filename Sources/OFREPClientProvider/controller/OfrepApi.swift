import Foundation
import OpenFeature

class OfrepAPI {
    private let networkingService: NetworkingService
    private let options: OfrepProviderOptions

    init(networkingService: NetworkingService, options: OfrepProviderOptions) {
        self.networkingService = networkingService
        self.options = options
    }

    // swiftlint:disable:next cyclomatic_complexity
    /// - Parameter sseMetadata: set only when an SSE `refetchEvaluation` event triggered this request;
    ///   sent as the `flagConfigEtag` / `flagConfigLastModified` query parameters.
    func postBulkEvaluateFlags(context: EvaluationContext?,
                               etag: String? = nil,
                               sseMetadata: SseRefetchMetadata? = nil)
    async throws -> (OfrepEvaluationResponse, HTTPURLResponse) {
        guard let url = URL(string: options.endpoint) else {
            throw InvalidOptions.invalidEndpoint(message: "endpoint [" + options.endpoint + "] is not valid")
        }
        let ofrepURL = Self.withSseMetadata(url.appendingPathComponent("ofrep/v1/evaluate/flags"), sseMetadata)
        var request = URLRequest(url: ofrepURL)
        request.httpMethod = "POST"
        request.timeoutInterval = options.timeout
        request.httpBody = try BulkEvaluationRequest.convertEvaluationContext(context: context).asJSONData()
        request.setValue(
            "application/json",
            forHTTPHeaderField: "Content-Type"
        )

        if let headers = options.headers {
            for (key, value) in headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }

        if let etag = etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        let (data, response) = try await networkingService.doRequest(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw OfrepError.httpResponseCastError
        }

        switch httpResponse.statusCode {
        case 200, 400:
            break // a 400 carries an OFREP bulk error body (errorCode / errorDetails)
        case 304:
            return (OfrepEvaluationResponse(flags: [], errorCode: nil, errorDetails: nil), httpResponse)
        case 401:
            throw OfrepError.apiUnauthorizedError(response: httpResponse)
        case 403:
            throw OfrepError.forbiddenError(response: httpResponse)
        case 429:
            throw OfrepError.apiTooManyRequestsError(response: httpResponse)
        default:
            throw OfrepError.unexpectedResponseError(response: httpResponse)
        }

        do {
            let dto = try JSONDecoder().decode(EvaluationResponseDTO.self, from: data)
            return (OfrepEvaluationResponse.fromEvaluationResponseDTO(dto: dto), httpResponse)
        } catch {
            throw OfrepError.unmarshallError(error: error)
        }
    }

    static func withSseMetadata(_ url: URL, _ metadata: SseRefetchMetadata?) -> URL {
        let items = [("flagConfigEtag", metadata?.etag), ("flagConfigLastModified", metadata?.lastModified)]
            .compactMap { name, value in value.flatMap { $0.isEmpty ? nil : URLQueryItem(name: name, value: $0) } }
        guard !items.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        components.queryItems = (components.queryItems ?? []) + items
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        return components.url ?? url
    }
}
