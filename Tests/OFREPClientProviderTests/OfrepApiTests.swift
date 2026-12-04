import XCTest
import Foundation
import OpenFeature
@testable import OFREPClientProvider

class OfrepApiTests: XCTestCase {
    var defaultEvaluationContext: ImmutableContext!
    var options = OfrepProviderOptions(endpoint: "http://localhost:1031/")
    override func setUp() {
        super.setUp()
        defaultEvaluationContext = ImmutableContext(
            targetingKey: "ede04e44-463d-40d1-8fc0-b1d6855578d0",
            structure: ImmutableStructure(attributes: [
                "email": .string("john.doe@gofeatureflag.org"),
                "name": .string("John Doe"),
                "age": .integer(2),
                "category": .double(2.2),
                "struct": .structure(["test": .string("test")]),
                "list": .list([.string("test1"), .string("test2")]),
            ]))
    }
    override func tearDown() {
        defaultEvaluationContext = nil
        super.tearDown()
    }

    func testShouldReturnAValidEvaluationResponse() async throws {
        let mockResponse = """
            {
              "flags": [
                {
                  "key": "badge-class",
                  "value": "green",
                  "reason": "DEFAULT",
                  "variant": "nocolor"
                },
                {
                  "key": "hide-logo",
                  "value": false,
                  "reason": "STATIC",
                  "variant": "var_false"
                },
                {
                  "key": "title-flag",
                  "value": "GO Feature Flag",
                  "reason": "DEFAULT",
                  "variant": "default_title",
                  "metadata": {
                    "description": "This flag controls the title of the feature flag",
                    "title": "Feature Flag Title"
                  }
                }
              ]
            }
        """
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8))
        let ofrepAPI = OfrepAPI(networkingService: mockService, options: options)

        do {
            let (evalResp, response) = try await ofrepAPI.postBulkEvaluateFlags(context: defaultEvaluationContext)
            XCTAssertFalse(evalResp.isError())
            XCTAssertEqual(response.statusCode, 200, "wrong http status")
            XCTAssertEqual(evalResp.flags.count, 3)
            XCTAssertEqual(evalResp.errorCode, nil)
            XCTAssertEqual(evalResp.errorDetails, nil)

            XCTAssertEqual(evalResp.flags[0].key, "badge-class")
            XCTAssertEqual(evalResp.flags[0].value, JSONValue.string("green"))
            XCTAssertEqual(evalResp.flags[0].reason, "DEFAULT")
            XCTAssertEqual(evalResp.flags[0].variant, "nocolor")
            XCTAssertEqual(evalResp.flags[0].errorCode, nil)
            XCTAssertEqual(evalResp.flags[0].errorDetails, nil)

            XCTAssertEqual(evalResp.flags[1].key, "hide-logo")
            XCTAssertEqual(evalResp.flags[1].value, JSONValue.bool(false))
            XCTAssertEqual(evalResp.flags[1].reason, "STATIC")
            XCTAssertEqual(evalResp.flags[1].variant, "var_false")
            XCTAssertEqual(evalResp.flags[1].errorCode, nil)
            XCTAssertEqual(evalResp.flags[1].errorDetails, nil)

            XCTAssertEqual(evalResp.flags[2].key, "title-flag")
            XCTAssertEqual(evalResp.flags[2].value, JSONValue.string("GO Feature Flag"))
            XCTAssertEqual(evalResp.flags[2].reason, "DEFAULT")
            XCTAssertEqual(evalResp.flags[2].variant, "default_title")
            XCTAssertEqual(evalResp.flags[2].errorCode, nil)
            XCTAssertEqual(evalResp.flags[2].errorDetails, nil)
//            XCTAssertEqual(evalResp.flags[2].metadata?["description"], Value.string("This flag controls the title of the feature flag"))
//            XCTAssertEqual(evalResp.flags[2].metadata?["title"], Value.string("Feature Flag Title"))
            XCTAssertEqual(response.value(forHTTPHeaderField: "ETag"), "33a64df551425fcc55e4d42a148795d9f25f89d4")
        } catch {
            XCTFail("exception thrown when doing the evaluation: \(error)")
        }
    }

    func testShouldThrowAnUnauthorizedError() async throws {
        let mockResponse = "{}"
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 401)
        let ofrepAPI = OfrepAPI(networkingService: mockService, options: options)
        do {
            _ = try await ofrepAPI.postBulkEvaluateFlags(context: defaultEvaluationContext)
            XCTFail("Should throw an exception")
        } catch let error as OfrepError {
            switch error {
            case .apiUnauthorizedError(let response):
                XCTAssertNotNil(response)
            default:
                XCTFail("Caught an unexpected OFREP error type: \(error)")
            }
        } catch {
            XCTFail("Caught an unexpected error type: \(error)")
        }
    }

    func testShouldThrowAForbiddenError() async throws {
        let mockResponse = "{}"
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 403)

        let ofrepAPI = OfrepAPI(networkingService: mockService, options: options)
        do {
            _ = try await ofrepAPI.postBulkEvaluateFlags(context: defaultEvaluationContext)
            XCTFail("Should throw an exception")
        } catch let error as OfrepError {
            switch error {
            case .forbiddenError(let response):
                XCTAssertNotNil(response)
            default:
                XCTFail("Caught an unexpected OFREP error type: \(error)")
            }
        } catch {
            XCTFail("Caught an unexpected error type: \(error)")
        }
    }

    func testShouldThrowTooManyRequest() async throws {
        let mockResponse = "{}"
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 429)

        let ofrepAPI = OfrepAPI(networkingService: mockService, options: options)
        do {
            _ = try await ofrepAPI.postBulkEvaluateFlags(context: defaultEvaluationContext)
            XCTFail("Should throw an exception")
        } catch let error as OfrepError {
            switch error {
            case .apiTooManyRequestsError(let response):
                XCTAssertNotNil(response)
                XCTAssertEqual(response.allHeaderFields["Retry-After"] as! String, "120")
            default:
                XCTFail("Caught an unexpected OFREP error type: \(error)")
            }
        } catch {
            XCTFail("Caught an unexpected error type: \(error)")
        }
    }

    func testShouldThrowUnexpectedError() async throws {
        let mockResponse = "{}"
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 500)

        let ofrepAPI = OfrepAPI(networkingService: mockService, options: options)
        do {
            _ = try await ofrepAPI.postBulkEvaluateFlags(context: defaultEvaluationContext)
            XCTFail("Should throw an exception")
        } catch let error as OfrepError {
            switch error {
            case .unexpectedResponseError(let response):
                XCTAssertNotNil(response)
            default:
                XCTFail("Caught an unexpected OFREP error type: \(error)")
            }
        } catch {
            XCTFail("Caught an unexpected error type: \(error)")
        }
    }

    func testShouldReturnaEvaluationResponseInError() async throws {
        let mockResponse = """
{"errorCode": "INVALID_CONTEXT", "errorDetails":"explanation of the error"}
"""
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 400)

        let ofrepAPI = OfrepAPI(networkingService: mockService, options: options)
        do {
            let (evalResp, httpResp) = try await ofrepAPI.postBulkEvaluateFlags(context: defaultEvaluationContext)
            XCTAssertTrue(evalResp.isError())
            XCTAssertEqual(evalResp.errorCode, ErrorCode.invalidContext)
            XCTAssertEqual(evalResp.errorDetails, "explanation of the error")
            XCTAssertEqual(httpResp.statusCode, 400)
        } catch {
            XCTFail("Caught an unexpected error type: \(error)")
        }
    }

    func testShouldReturnaEvaluationResponseIfWeReceiveA304() async throws {
        let mockResponse = ""
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 304)

        let ofrepAPI = OfrepAPI(networkingService: mockService, options: options)
        do {
            let (evalResp, httpResp) = try await ofrepAPI.postBulkEvaluateFlags(context: defaultEvaluationContext)
            XCTAssertFalse(evalResp.isError())
            XCTAssertEqual(httpResp.statusCode, 304)
        } catch {
            XCTFail("Caught an unexpected error type: \(error)")
        }
    }

    func testShouldSendEmptyContextWhenContextIsNil() async throws {
        let service = ScriptedNetworkingService { _, _ in ScriptedNetworkingService.flags(variant: "a") }
        let ofrepAPI = OfrepAPI(networkingService: service, options: options)
        _ = try await ofrepAPI.postBulkEvaluateFlags(context: nil)

        let body = try XCTUnwrap(service.requests.first?.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual((json["context"] as? [String: Any])?.count, 0)
    }

    func testShouldOmitEmptyTargetingKeyAndLetTheServerDecide() async throws {
        let service = ScriptedNetworkingService { _, _ in ScriptedNetworkingService.flags(variant: "a") }
        let ofrepAPI = OfrepAPI(networkingService: service, options: options)
        let ctx = ImmutableContext(attributes: ["email": .string("john.doe@gofeatureflag.org")])
        _ = try await ofrepAPI.postBulkEvaluateFlags(context: ctx)

        let body = try XCTUnwrap(service.requests.first?.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let context = try XCTUnwrap(json["context"] as? [String: Any])
        XCTAssertNil(context["targetingKey"])
        XCTAssertEqual(context["email"] as? String, "john.doe@gofeatureflag.org")
    }

    func testShouldTreatStatusesOutsideTheSpecAsUnexpected() async throws {
        for status in [201, 302, 404, 500] {
            let service = ScriptedNetworkingService { _, _ in .init(status: status, body: "{}") }
            let ofrepAPI = OfrepAPI(networkingService: service, options: options)
            do {
                _ = try await ofrepAPI.postBulkEvaluateFlags(context: defaultEvaluationContext)
                XCTFail("status \(status) should throw")
            } catch OfrepError.unexpectedResponseError(let response) {
                XCTAssertEqual(response.statusCode, status)
                XCTAssertEqual(OfrepError.unexpectedResponseError(response: response).localizedDescription,
                               "the OFREP API returned an unexpected HTTP status \(status)")
            }
        }
    }

    func testShouldThrowWithInvalidOptions() async throws {
        let mockResponse = """
        {
            "flags": [
                {
                    "key": "badge-class",
                    "value": "",
                    "reason": "DEFAULT",
                    "variant": "nocolor"
                }
            ]
        }
        """
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 200)
        let testOptions = OfrepProviderOptions(endpoint: "")
        let ofrepAPI = OfrepAPI(networkingService: mockService, options: testOptions)
        do {
            _ = try await ofrepAPI.postBulkEvaluateFlags(context: defaultEvaluationContext)
            XCTFail("Should throw an exception")
        } catch _ as InvalidOptions {
            return
        } catch {
            XCTFail("Caught an unexpected error type: \(error)")
        }
    }

    func testShouldApplyTimeoutToRequest() async throws {
        let mockService = MockNetworkingService(mockStatus: 200)
        _ = try? await OfrepAPI(networkingService: mockService, options: options)
            .postBulkEvaluateFlags(context: defaultEvaluationContext)
        XCTAssertEqual(mockService.lastRequest?.timeoutInterval, 10)

        let custom = OfrepProviderOptions(endpoint: "http://localhost:1031/", timeout: 2.5)
        _ = try? await OfrepAPI(networkingService: mockService, options: custom)
            .postBulkEvaluateFlags(context: defaultEvaluationContext)
        XCTAssertEqual(mockService.lastRequest?.timeoutInterval, 2.5)
    }

    func testShouldETagShouldNotMatch() async throws {
        let mockResponse = """
        {
            "flags": [
                {
                    "key": "badge-class",
                    "value": "green",
                    "reason": "DEFAULT",
                    "variant": "nocolor"
                }
            ]
        }
        """
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 200)
        let ofrepAPI = OfrepAPI(networkingService: mockService, options: options)
        do {
            let (_, httpResp) = try await ofrepAPI.postBulkEvaluateFlags(context: defaultEvaluationContext)
            let etag = httpResp.value(forHTTPHeaderField: "ETag")
            XCTAssertNotNil(etag)

            let (_, httpResp2) = try await ofrepAPI.postBulkEvaluateFlags(context: defaultEvaluationContext, etag: etag)
            XCTAssertEqual(httpResp2.statusCode, 304)
            XCTAssertEqual(mockService.lastRequest?.value(forHTTPHeaderField: "If-None-Match"), etag)
        } catch {
            XCTFail("Caught an unexpected error type: \(error)")
        }
    }

    func testShouldSerializeDateContextValuesAsISO8601() async throws {
        let mockService = MockNetworkingService(mockStatus: 200)
        let ofrepAPI = OfrepAPI(networkingService: mockService, options: options)
        let date = Date(timeIntervalSince1970: 1_704_164_645) // 2024-01-02T03:04:05Z
        defaultEvaluationContext = defaultEvaluationContext.withAttributes([
            "signup": .date(date),
            "nested": .structure(["at": .date(date)]),
        ])

        _ = try await ofrepAPI.postBulkEvaluateFlags(context: defaultEvaluationContext)

        let body = try XCTUnwrap(mockService.lastRequest?.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let context = try XCTUnwrap(json["context"] as? [String: Any])
        XCTAssertEqual(context["signup"] as? String, "2024-01-02T03:04:05Z")
        XCTAssertEqual((context["nested"] as? [String: Any])?["at"] as? String, "2024-01-02T03:04:05Z")
        XCTAssertEqual(context["targetingKey"] as? String, "ede04e44-463d-40d1-8fc0-b1d6855578d0")
    }

    func testShouldThrowInsteadOfCrashingOnNonJSONContextValue() async throws {
        let mockService = MockNetworkingService(mockStatus: 200)
        let ofrepAPI = OfrepAPI(networkingService: mockService, options: options)
        defaultEvaluationContext = defaultEvaluationContext.withAttribute(key: "ratio", value: .double(.nan))
        do {
            _ = try await ofrepAPI.postBulkEvaluateFlags(context: defaultEvaluationContext)
            XCTFail("Should throw an exception")
        } catch OpenFeatureError.invalidContextError {
            XCTAssertEqual(mockService.callCounter, 0, "no request should be sent")
        }
    }

    func testShouldDecodeWholeNumberAsDouble() throws {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data("1.0".utf8))
        XCTAssertEqual(value.asDouble(), 1.0)
        XCTAssertEqual(value.asInteger(), 1)
    }

    func testShouldReadRetryAfterCaseInsensitively() throws {
        let url = try XCTUnwrap(URL(string: "http://localhost:1031/"))
        let seconds = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil,
                                      headerFields: ["retry-after": "120"])!
        let retryAt = try XCTUnwrap(OfrepClientProvider.getRetryAfterDate(from: seconds))
        XCTAssertEqual(retryAt.timeIntervalSinceNow, 120, accuracy: 5)

        let httpDate = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil,
                                       headerFields: ["retry-after": "Wed, 21 Oct 2015 07:28:00 GMT"])!
        XCTAssertEqual(OfrepClientProvider.getRetryAfterDate(from: httpDate),
                       Date(timeIntervalSince1970: 1_445_412_480))
    }
}
