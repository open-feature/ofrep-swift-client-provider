import XCTest
import Combine
import Foundation
import OpenFeature
@testable import OFREPClientProvider

class ProviderTests: XCTestCase {
    var defaultEvaluationContext: ImmutableContext!
    var cancellables: Set<AnyCancellable> = []

    override func setUp() {
        super.setUp()
        cancellables = []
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

    private static func isError(_ event: ProviderEvent, code: ErrorCode) -> Bool {
        if case .error(let details) = event {
            return details?.errorCode == code
        }
        return false
    }

    override func tearDown() {
        cancellables = []
        defaultEvaluationContext = nil
        super.tearDown()
    }

    func testProviderMetadataName() async {
        let options = OfrepProviderOptions(endpoint: "https://localhost:1031")
        let provider = OfrepClientProvider(options: options)
        XCTAssertEqual(provider.metadata.name, "OFREP Swift Client provider")
    }

    func testShouldBeInFATALStatusIf401ErrorDuringInitialise() async {
        let mockResponse = "{}"
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 401)

        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)

        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        XCTAssertEqual(api.getProviderStatus(), ProviderStatus.fatal)
    }

    func testShouldBeInFATALStatusIf403ErrorDuringInitialise() async {
        let mockResponse = "{}"
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 403)

        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)

        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        XCTAssertEqual(api.getProviderStatus(), ProviderStatus.fatal)
    }

    func testShouldBeInErrorStatusIf429ErrorDuringInitialise() async {
        let mockResponse = "{}"
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 429)

        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()

        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if !Self.isError(event, code: .general) {
                XCTFail("If OFREP API returns a 429 we should receive an ERROR event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3.0)
        cancellable.cancel()
    }

    func testShouldBeInErrorStatusIfErrorTargetingKeyIsMissing() async {
        let mockResponse = """
{
    "errorCode": "TARGETING_KEY_MISSING",
    "errorDetails": "Error details about TARGETING_KEY_MISSING"

}
"""
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 400)

        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()

        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if !Self.isError(event, code: .targetingKeyMissing) {
                XCTFail("If OFREP API returns a 400 for TARGETING_KEY_MISSING we should receive an ERROR event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()
    }

    func testShouldBeInErrorStatusIfErrorInvalidContext() async {
        let mockResponse = """
{
    "errorCode": "INVALID_CONTEXT",
    "errorDetails": "Error details about INVALID_CONTEXT"
}
"""
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 400)

        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()
        let expectation = XCTestExpectation(description: "waiting 1st event")

        let cancellable = api.observe().sink { event in
            if !Self.isError(event, code: .invalidContext) {
                XCTFail("If OFREP API returns a 400 for INVALID_CONTEXT we should receive an ERROR event, received: \(String(describing: event))")
            }
            expectation.fulfill()
        }

        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()
    }

    func testShouldBeInErrorStatusIfErrorParseError() async {
        let mockResponse = """
{
    "errorCode": "PARSE_ERROR",
    "errorDetails": "Error details about PARSE_ERROR"
}
"""
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 400)

        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)

        let api = OpenFeatureAPI()

        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if !Self.isError(event, code: .parseError) {
                XCTFail("If OFREP API returns a 400 for PARSE_ERROR we should receive an ERROR event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }

        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()
    }

    func testShouldReturnAFlagNotFoundErrorIfTheFlagDoesNotExist() async {
        let mockService = MockNetworkingService( mockStatus: 200)

        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)

        let api = OpenFeatureAPI()
        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if event != .ready(nil) {
                XCTFail("If OFREP API returns a 200 we should receive a ready event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()

        let client = api.getClient()
        let details = client.getBooleanDetails(key: "non-existant-flag", defaultValue: false)
        XCTAssertEqual(details.errorCode, ErrorCode.flagNotFound)
    }

    func testShouldReturnEvaluationDetailsIfTheFlagExists() async {
        let mockService = MockNetworkingService( mockStatus: 200)

        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()
        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if event != .ready(nil) {
                XCTFail("If OFREP API returns a 200 we should receive a ready event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()

        let client = api.getClient()
        let details = client.getBooleanDetails(key: "my-flag", defaultValue: false)
        XCTAssertEqual(details.errorCode, nil)
        XCTAssertEqual(details.value, true)
        XCTAssertEqual(details.errorMessage, nil)
        XCTAssertEqual(details.flagKey, "my-flag")
        XCTAssertEqual(details.reason, "STATIC")
        XCTAssertEqual(details.variant, "variantA")
    }

    func testShouldReturnParseErrorIfTheAPIReturnTheError() async {
        let mockResponse = """
{
  "flags": [
    {
      "value": true,
      "key": "my-flag",
      "reason": "STATIC",
      "variant": "variantA",
      "metadata": {
        "additionalProp1": true,
        "additionalProp2": true,
        "additionalProp3": true
      }
    },
    {
      "key": "my-other-flag",
      "errorCode": "PARSE_ERROR",
      "errorDetails": "Error details about PARSE_ERROR"
    }
  ]
}
"""
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 200)

        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()
        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if event != .ready(nil) {
                XCTFail("If OFREP API returns a 200 we should receive a ready event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()

        let client = api.getClient()
        let details = client.getBooleanDetails(key: "my-other-flag", defaultValue: false)
        XCTAssertEqual(details.errorCode, ErrorCode.parseError)
        XCTAssertEqual(details.value, false)
        XCTAssertEqual(details.errorMessage, "Parse error: Error details about PARSE_ERROR")
        XCTAssertEqual(details.flagKey, "my-other-flag")
        XCTAssertEqual(details.reason, Reason.error.rawValue)
        XCTAssertEqual(details.variant, nil)
    }

    func testShouldSendAContextChangedEventIfContextChanged() async {
        let mockService = MockNetworkingService(mockStatus: 200)

        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            pollInterval: 0,
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)

        let api = OpenFeatureAPI()
        let expect = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            switch event {
            case .ready:
                expect.fulfill()
            default:
                XCTFail("If OFREP API returns a 200 we should receive a ready event, received: \(String(describing: event)))")
                expect.fulfill()
            }
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expect], timeout: 3)
        cancellable.cancel()

        let client = api.getClient()
        let details = client.getBooleanDetails(key: "my-flag", defaultValue: false)
        XCTAssertEqual(details.errorCode, nil)
        XCTAssertEqual(details.value, true)
        XCTAssertEqual(details.errorMessage, nil)
        XCTAssertEqual(details.flagKey, "my-flag")
        XCTAssertEqual(details.reason, "STATIC")
        XCTAssertEqual(details.variant, "variantA")

        let newContext = ImmutableContext(
            targetingKey: "second-context",
            structure: ImmutableStructure(attributes: ["email": .string("batman@gofeatureflag.org")]))

        let expectation1 = expectation(description: "event 1")
        let expectation2 = expectation(description: "event 2")
        var receivedEvents = [ProviderEvent]()
        // dropFirst: late subscribers get the current status (.ready) replayed first.
        api.observe().dropFirst().sink { event in
            receivedEvents.append(event)
            switch receivedEvents.count {
            case 1:
                expectation1.fulfill()
            case 2:
                expectation2.fulfill()
            default:
                break
            }
        }.store(in: &cancellables)
        api.setEvaluationContext(evaluationContext: newContext)
        await fulfillment(of: [expectation1, expectation2], timeout: 5)
        let expectedEvents: [ProviderEvent] = [.reconciling(nil), .contextChanged(nil)]
        XCTAssertEqual(receivedEvents, expectedEvents, "The events were not received in the expected order.")

        let details2 = client.getBooleanDetails(key: "my-flag", defaultValue: false)
        XCTAssertEqual(details2.errorCode, nil)
        XCTAssertEqual(details2.value, false)
        XCTAssertEqual(details2.errorMessage, nil)
        XCTAssertEqual(details2.flagKey, "my-flag")
        XCTAssertEqual(details2.reason, "TARGETING_MATCH")
        XCTAssertEqual(details2.variant, "variantB")
    }

    func testShouldNotTryToCallTheAPIBeforeRetryAfterHeader() async {
        let mockService = MockNetworkingService(mockStatus: 200)

        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            pollInterval: 1,
            networkService: mockService)
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()

        let ctx = ImmutableContext(targetingKey: "429")

        let expectation1 = expectation(description: "Ready event")
        let expectation2 = expectation(description: "Stale event")
        var receivedEvents = [ProviderEvent]()
        api.observe().sink { event in
            receivedEvents.append(event)
            switch receivedEvents.count {
            case 1:
                expectation1.fulfill()
            case 2:
                expectation2.fulfill()
            default:
                break
            }
        }.store(in: &cancellables)
        await api.setProviderAndWait(provider: provider, initialContext: ctx)
        await fulfillment(of: [expectation1, expectation2], timeout: 5)
        let expectedEvents: [ProviderEvent] = [.ready(nil), .stale(nil)]
        XCTAssertEqual(receivedEvents, expectedEvents, "The events were not received in the expected order.")
        XCTAssertEqual(2, mockService.callCounter, "we should stop calling the API if we got a 429")
    }

    func testShouldSendAConfigurationChangedEventWhenNewFlagIsSend() async {
        let mockResponse = """
{
  "flags": [
    {
      "value": true,
      "key": "my-flag",
      "reason": "STATIC",
      "variant": "variantA",
      "metadata": {
        "additionalProp1": true,
        "additionalProp2": true,
        "additionalProp3": true
      }
    }
  ]
}
"""
        let mockService = MockNetworkingService(mockData: mockResponse.data(using: .utf8), mockStatus: 200)

        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            pollInterval: 1,
            networkService: mockService)
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()

        let ctx = ImmutableContext(targetingKey: "test-change-config")

        await api.setProviderAndWait(provider: provider, initialContext: ctx)
        let client = api.getClient()

        let details = client.getBooleanDetails(key: "my-flag", defaultValue: false)
        XCTAssertEqual(details.errorCode, nil)
        XCTAssertEqual(details.value, true)
        XCTAssertEqual(details.errorMessage, nil)
        XCTAssertEqual(details.flagKey, "my-flag")
        XCTAssertEqual(details.reason, "STATIC")
        XCTAssertEqual(details.variant, "variantA")

        let expectation1 = expectation(description: "ConfigurationChanged event")
        var receivedEvents = [ProviderEvent]()
        // dropFirst: late subscribers get the current status (.ready) replayed first.
        api.observe().dropFirst().sink { event in
            receivedEvents.append(event)
            switch receivedEvents.count {
            case 1:
                expectation1.fulfill()
            default:
                break
            }
        }.store(in: &cancellables)
        await fulfillment(of: [expectation1], timeout: 5)
        let expectedEvents: [ProviderEvent] = [.configurationChanged(nil)]
        XCTAssertEqual(receivedEvents, expectedEvents, "The events were not received in the expected order.")

        let details2 = client.getBooleanDetails(key: "my-flag", defaultValue: false)
        XCTAssertEqual(details2.errorCode, nil)
        XCTAssertEqual(details2.value, false)
        XCTAssertEqual(details2.errorMessage, nil)
        XCTAssertEqual(details2.flagKey, "my-flag")
        XCTAssertEqual(details2.reason, "TARGETING_MATCH")
        XCTAssertEqual(details2.variant, "variantB")
    }

    func testShouldReturnAValidEvaluationForBool() async {
        let mockService = MockNetworkingService( mockStatus: 200)
        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()
        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if event != .ready(nil) {
                XCTFail("If OFREP API returns a 200 we should receive a ready event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()

        let client = api.getClient()
        let details = client.getBooleanDetails(key: "bool-flag", defaultValue: false)
        XCTAssertEqual(details.errorCode, nil)
        XCTAssertEqual(details.errorMessage, nil)
        XCTAssertEqual(details.value, true)
        XCTAssertEqual(details.flagKey, "bool-flag")
        XCTAssertEqual(details.reason, "TARGETING_MATCH")
        XCTAssertEqual(details.variant, "variantA")
        XCTAssertEqual(details.flagMetadata.count, 3)
        XCTAssertEqual(details.flagMetadata["additionalProp2"], FlagMetadataValue.string("value"))
        XCTAssertEqual(details.flagMetadata["additionalProp1"], FlagMetadataValue.boolean(true))
        XCTAssertEqual(details.flagMetadata["additionalProp3"], FlagMetadataValue.integer(123))
    }

    func testShouldReturnAValidEvaluationForInt() async {
        let mockService = MockNetworkingService( mockStatus: 200)
        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()
        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if event != .ready(nil) {
                XCTFail("If OFREP API returns a 200 we should receive a ready event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()

        let client = api.getClient()
        let details = client.getIntegerDetails(key: "int-flag", defaultValue: 1)
        XCTAssertEqual(details.errorCode, nil)
        XCTAssertEqual(details.errorMessage, nil)
        XCTAssertEqual(details.value, 1234)
        XCTAssertEqual(details.flagKey, "int-flag")
        XCTAssertEqual(details.reason, "TARGETING_MATCH")
        XCTAssertEqual(details.variant, "variantA")
        XCTAssertEqual(details.flagMetadata.count, 3)
        XCTAssertEqual(details.flagMetadata["additionalProp2"], FlagMetadataValue.string("value"))
        XCTAssertEqual(details.flagMetadata["additionalProp1"], FlagMetadataValue.boolean(true))
        XCTAssertEqual(details.flagMetadata["additionalProp3"], FlagMetadataValue.integer(123))
    }

    func testShouldReturnAValidEvaluationForDouble() async {
        let mockService = MockNetworkingService( mockStatus: 200)
        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()
        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if event != .ready(nil) {
                XCTFail("If OFREP API returns a 200 we should receive a ready event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()
        let client = api.getClient()
        let details = client.getDoubleDetails(key: "double-flag", defaultValue: 1.1)
        XCTAssertEqual(details.errorCode, nil)
        XCTAssertEqual(details.errorMessage, nil)
        XCTAssertEqual(details.value, 12.34)
        XCTAssertEqual(details.flagKey, "double-flag")
        XCTAssertEqual(details.reason, "TARGETING_MATCH")
        XCTAssertEqual(details.variant, "variantA")
        XCTAssertEqual(details.flagMetadata["additionalProp2"], FlagMetadataValue.string("value"))
        XCTAssertEqual(details.flagMetadata["additionalProp1"], FlagMetadataValue.boolean(true))
        XCTAssertEqual(details.flagMetadata["additionalProp3"], FlagMetadataValue.integer(123))
    }

    func testShouldReturnAValidEvaluationForString() async {
        let mockService = MockNetworkingService( mockStatus: 200)
        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()
        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if event != .ready(nil) {
                XCTFail("If OFREP API returns a 200 we should receive a ready event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()
        let client = api.getClient()
        let details = client.getStringDetails(key: "string-flag", defaultValue: "1")
        XCTAssertEqual(details.errorCode, nil)
        XCTAssertEqual(details.errorMessage, nil)
        XCTAssertEqual(details.value, "1234value")
        XCTAssertEqual(details.flagKey, "string-flag")
        XCTAssertEqual(details.reason, "TARGETING_MATCH")
        XCTAssertEqual(details.variant, "variantA")
        XCTAssertEqual(details.flagMetadata["additionalProp2"], FlagMetadataValue.string("value"))
        XCTAssertEqual(details.flagMetadata["additionalProp1"], FlagMetadataValue.boolean(true))
        XCTAssertEqual(details.flagMetadata["additionalProp3"], FlagMetadataValue.integer(123))
    }

    func testShouldReturnAValidEvaluationForArray() async {
        let mockService = MockNetworkingService( mockStatus: 200)
        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()
        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if event != .ready(nil) {
                XCTFail("If OFREP API returns a 200 we should receive a ready event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()
        let client = api.getClient()
        let details = client.getObjectDetails(key: "array-flag", defaultValue: Value.list([Value.string("1")]))
        XCTAssertEqual(details.errorCode, nil)
        XCTAssertEqual(details.errorMessage, nil)
        XCTAssertEqual(details.value, Value.list([Value.integer(1234), Value.integer(5678)]))
        XCTAssertEqual(details.flagKey, "array-flag")
        XCTAssertEqual(details.reason, "TARGETING_MATCH")
        XCTAssertEqual(details.variant, "variantA")
        XCTAssertEqual(details.flagMetadata["additionalProp2"], FlagMetadataValue.string("value"))
        XCTAssertEqual(details.flagMetadata["additionalProp1"], FlagMetadataValue.boolean(true))
        XCTAssertEqual(details.flagMetadata["additionalProp3"], FlagMetadataValue.integer(123))
    }

    func testShouldReturnAValidEvaluationForObject() async {
        let mockService = MockNetworkingService( mockStatus: 200)
        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()
        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if event != .ready(nil) {
                XCTFail("If OFREP API returns a 200 we should receive a ready event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()
        let client = api.getClient()
        let details = client.getObjectDetails(key: "object-flag", defaultValue: Value.list([Value.string("1")]))
        XCTAssertEqual(details.errorCode, nil)
        XCTAssertEqual(details.errorMessage, nil)
        XCTAssertEqual(details.value, Value.structure(["testValue": Value.structure(["toto": Value.integer(1234)])]))
        XCTAssertEqual(details.flagKey, "object-flag")
        XCTAssertEqual(details.reason, "TARGETING_MATCH")
        XCTAssertEqual(details.variant, "variantA")
        XCTAssertEqual(details.flagMetadata["additionalProp2"], FlagMetadataValue.string("value"))
        XCTAssertEqual(details.flagMetadata["additionalProp1"], FlagMetadataValue.boolean(true))
        XCTAssertEqual(details.flagMetadata["additionalProp3"], FlagMetadataValue.integer(123))
    }

    func testShouldReturnTypeMismatchBool() async {
        let mockService = MockNetworkingService( mockStatus: 200)
        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()
        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if event != .ready(nil) {
                XCTFail("If OFREP API returns a 200 we should receive a ready event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()
        let client = api.getClient()
        let details = client.getBooleanDetails(key: "object-flag", defaultValue: false)
        XCTAssertEqual(details.errorCode, ErrorCode.typeMismatch)
        XCTAssertEqual(details.value, false)
        XCTAssertEqual(details.flagKey, "object-flag")
    }

    func testShouldReturnTypeMismatchString() async {
        let mockService = MockNetworkingService( mockStatus: 200)
        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()
        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if event != .ready(nil) {
                XCTFail("If OFREP API returns a 200 we should receive a ready event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()
        let client = api.getClient()
        let details = client.getStringDetails(key: "object-flag", defaultValue: "default")
        XCTAssertEqual(details.errorCode, ErrorCode.typeMismatch)
        XCTAssertEqual(details.value, "default")
        XCTAssertEqual(details.flagKey, "object-flag")
    }

    func testShouldReturnTypeMismatchInt() async {
        let mockService = MockNetworkingService( mockStatus: 200)
        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()
        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if event != .ready(nil) {
                XCTFail("If OFREP API returns a 200 we should receive a ready event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()
        let client = api.getClient()
        let details = client.getIntegerDetails(key: "object-flag", defaultValue: 1)
        XCTAssertEqual(details.errorCode, ErrorCode.typeMismatch)
        XCTAssertEqual(details.value, 1)
        XCTAssertEqual(details.flagKey, "object-flag")
    }

    func testShouldReturnTypeMismatchDouble() async {
        let mockService = MockNetworkingService( mockStatus: 200)
        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()
        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if event != .ready(nil) {
                XCTFail("If OFREP API returns a 200 we should receive a ready event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()
        let client = api.getClient()
        let details = client.getDoubleDetails(key: "object-flag", defaultValue: 1.1)
        XCTAssertEqual(details.errorCode, ErrorCode.typeMismatch)
        XCTAssertEqual(details.value, 1.1)
        XCTAssertEqual(details.flagKey, "object-flag")
    }

    func testShouldReturnTypeMismatchObject() async {
        let mockService = MockNetworkingService( mockStatus: 200)
        let options = OfrepProviderOptions(
            endpoint: "http://localhost:1031/",
            networkService: mockService
        )
        let provider = OfrepClientProvider(options: options)
        let api = OpenFeatureAPI()
        let expectation = XCTestExpectation(description: "waiting 1st event")
        let cancellable = api.observe().sink { event in
            if event != .ready(nil) {
                XCTFail("If OFREP API returns a 200 we should receive a ready event, received: \(String(describing: event)))")
            }
            expectation.fulfill()
        }
        await api.setProviderAndWait(provider: provider, initialContext: defaultEvaluationContext)
        await fulfillment(of: [expectation], timeout: 3)
        cancellable.cancel()
        let client = api.getClient()
        let details = client.getObjectDetails(key: "bool-flag", defaultValue: Value.list([Value.string("1")]))
        XCTAssertEqual(details.errorCode, ErrorCode.typeMismatch)
        XCTAssertEqual(details.value, Value.list([Value.string("1")]))
        XCTAssertEqual(details.flagKey, "bool-flag")
    }

    // MARK: - Concurrency & lifecycle

    private func makeProvider(_ service: NetworkingService, pollInterval: TimeInterval = 0) -> OfrepClientProvider {
        OfrepClientProvider(options: OfrepProviderOptions(
            endpoint: "http://localhost:1031/", pollInterval: pollInterval, networkService: service))
    }

    func testShouldDropResultOfSupersededContextChange() async {
        let service = ScriptedNetworkingService { key, _ in
            switch key {
            case "slow": return ScriptedNetworkingService.flags(variant: "slow", delay: 0.5)
            default: return ScriptedNetworkingService.flags(variant: key)
            }
        }
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: makeProvider(service), initialContext: ImmutableContext(targetingKey: "init"))

        // Second change arrives while the first one's request is still in flight.
        api.setEvaluationContext(evaluationContext: ImmutableContext(targetingKey: "slow"))
        await api.setEvaluationContextAndWait(evaluationContext: ImmutableContext(targetingKey: "fast"))
        try? await Task.sleep(nanoseconds: 800_000_000) // let the slow response land

        let details = api.getClient().getBooleanDetails(key: "my-flag", defaultValue: false)
        XCTAssertEqual(details.variant, "fast", "a late response for an older context must not overwrite the cache")
        XCTAssertEqual(api.getProviderStatus(), .ready)
    }

    func testShouldClearFlagsWhenContextChangeIsRateLimitedAndRecoverByPolling() async {
        let service = ScriptedNetworkingService { key, call in
            if key == "user-b" && call == 0 {
                return .init(status: 429, headers: ["Retry-After": "1"])
            }
            return ScriptedNetworkingService.flags(variant: key)
        }
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: makeProvider(service, pollInterval: 1),
                                     initialContext: ImmutableContext(targetingKey: "user-a"))
        let recorder = EventRecorder(api.observe().dropFirst().eraseToAnyPublisher())

        await api.setEvaluationContextAndWait(evaluationContext: ImmutableContext(targetingKey: "user-b"))
        let duringRateLimit = api.getClient().getBooleanDetails(key: "my-flag", defaultValue: false)
        XCTAssertEqual(duringRateLimit.errorCode, .providerNotReady, "user-a's flags must not be served to user-b")
        XCTAssertEqual(api.getProviderStatus(), .error)

        await waitUntil { recorder.kinds.count >= 4 }
        XCTAssertEqual(recorder.kinds, ["reconciling", "error", "ready", "configurationChanged"])
        XCTAssertEqual(api.getClient().getBooleanDetails(key: "my-flag", defaultValue: false).variant, "user-b")
    }

    func testShouldRefetchWhenAppReturnsToForeground() async throws {
        let service = ScriptedNetworkingService { _, call in
            ScriptedNetworkingService.flags(variant: call == 0 ? "a" : "b")
        }
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: makeProvider(service), initialContext: ImmutableContext(targetingKey: "user"))
        XCTAssertEqual(service.requests.count, 1, "no timer polling by default")

        NotificationCenter.default.post(name: try XCTUnwrap(OfrepClientProvider.foregroundNotification), object: nil)
        await waitUntil { api.getClient().getBooleanDetails(key: "my-flag", defaultValue: false).variant == "b" }
        XCTAssertEqual(service.requests.count, 2)
    }

    func testShouldSkipForegroundRefreshWhileContextChangeIsInFlight() async throws {
        let service = ScriptedNetworkingService { key, _ in
            key == "slow" ? ScriptedNetworkingService.flags(variant: key, delay: 0.5)
                          : ScriptedNetworkingService.flags(variant: key)
        }
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: makeProvider(service), initialContext: ImmutableContext(targetingKey: "init"))
        let recorder = EventRecorder(api.observe().dropFirst().eraseToAnyPublisher())

        api.setEvaluationContext(evaluationContext: ImmutableContext(targetingKey: "slow"))
        await waitUntil { service.requests.count == 2 }
        NotificationCenter.default.post(name: try XCTUnwrap(OfrepClientProvider.foregroundNotification), object: nil)
        await waitUntil { recorder.kinds.count >= 2 }
        try? await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(service.requests.count, 2, "no duplicate fetch while the context change is in flight")
        XCTAssertEqual(recorder.kinds, ["reconciling", "contextChanged"])
    }

    func testShouldGoStaleWhenPollingFailsAndRecover() async {
        let service = ScriptedNetworkingService { _, call in
            switch call {
            case 0: return ScriptedNetworkingService.flags(variant: "a")
            case 1: return .init(status: 500)
            default: return ScriptedNetworkingService.flags(variant: "b")
            }
        }
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: makeProvider(service, pollInterval: 1),
                                     initialContext: ImmutableContext(targetingKey: "user"))
        let recorder = EventRecorder(api.observe().dropFirst().eraseToAnyPublisher())

        await waitUntil { recorder.kinds.count >= 3 }
        XCTAssertEqual(recorder.kinds, ["stale", "ready", "configurationChanged"])
        XCTAssertEqual(api.getClient().getBooleanDetails(key: "my-flag", defaultValue: false).variant, "b")
    }

    func testShouldRecoverFromFailedInitializationAndKeepETagInSyncWithCache() async {
        let service = ScriptedNetworkingService { _, call in
            switch call {
            case 0: return .init(headers: ["ETag": "bad"], body: "{not json")
            case 1: return ScriptedNetworkingService.flags(variant: "a", etag: "good")
            default: return .init(status: 304)
            }
        }
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: makeProvider(service, pollInterval: 1),
                                     initialContext: ImmutableContext(targetingKey: "user"))
        XCTAssertEqual(api.getProviderStatus(), .error)

        await waitUntil { service.requests.count >= 3 }
        let sentETags = service.requests.map { $0.value(forHTTPHeaderField: "If-None-Match") }
        XCTAssertEqual(sentETags.prefix(3), [nil, nil, "good"], "an ETag is only sent for flags actually in the cache")
        XCTAssertEqual(api.getProviderStatus(), .ready)
        XCTAssertEqual(api.getClient().getBooleanDetails(key: "my-flag", defaultValue: false).variant, "a")
    }

    func testShouldNotPollBeforeFirstInterval() async {
        let service = ScriptedNetworkingService { _, _ in ScriptedNetworkingService.flags(variant: "a") }
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: makeProvider(service, pollInterval: 1),
                                     initialContext: ImmutableContext(targetingKey: "user"))
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(service.requests.count, 1, "the first poll should wait one full interval after initialize")
    }

    func testShouldNotGoStaleWhenSupersededPollFails() async {
        let service = ScriptedNetworkingService { key, call in
            if call == 1 { return .init(status: 500, delay: 0.5) } // the first poll, still in flight at the context change
            return ScriptedNetworkingService.flags(variant: key)
        }
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: makeProvider(service, pollInterval: 0.3),
                                     initialContext: ImmutableContext(targetingKey: "a"))
        let recorder = EventRecorder(api.observe().dropFirst().eraseToAnyPublisher())

        await waitUntil { service.requests.count == 2 }
        await api.setEvaluationContextAndWait(evaluationContext: ImmutableContext(targetingKey: "b"))
        try? await Task.sleep(nanoseconds: 600_000_000) // let the slow poll fail

        XCTAssertFalse(recorder.kinds.contains("stale"), "a superseded poll's error must not mark the new context stale")
        XCTAssertEqual(api.getProviderStatus(), .ready)
    }

    func testShouldGoStaleWhilePollingIsRateLimited() async {
        let service = ScriptedNetworkingService { key, call in
            // The first poll gets a 429 but is superseded by the context change, so only Retry-After survives it.
            if call == 1 { return .init(status: 429, headers: ["Retry-After": "5"], delay: 0.5) }
            return ScriptedNetworkingService.flags(variant: key)
        }
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: makeProvider(service, pollInterval: 0.3),
                                     initialContext: ImmutableContext(targetingKey: "a"))

        await waitUntil { service.requests.count == 2 }
        await api.setEvaluationContextAndWait(evaluationContext: ImmutableContext(targetingKey: "b"))
        XCTAssertEqual(api.getProviderStatus(), .ready)

        await waitUntil { api.getProviderStatus() == .stale }
        XCTAssertEqual(api.getProviderStatus(), .stale, "polls skipped for Retry-After should mark the flags stale")
        XCTAssertEqual(api.getClient().getBooleanDetails(key: "my-flag", defaultValue: false).variant, "b")
    }

    func testShouldStopPollingWhenProviderIsReplaced() async {
        let service = ScriptedNetworkingService { _, _ in ScriptedNetworkingService.flags(variant: "a") }
        let provider = makeProvider(service, pollInterval: 0.3)
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: provider, initialContext: ImmutableContext(targetingKey: "user"))
        await waitUntil { service.requests.count >= 2 }

        let other = ScriptedNetworkingService { _, _ in ScriptedNetworkingService.flags(variant: "b") }
        await api.setProviderAndWait(provider: makeProvider(other))
        await waitUntil { provider.status == .notReady }
        let countAtShutdown = service.requests.count
        try? await Task.sleep(nanoseconds: 1_000_000_000)

        XCTAssertEqual(service.requests.count, countAtShutdown, "the replaced provider must stop polling")
    }

    // MARK: - Spec & errors

    func testShouldBeReadyWithoutInitialContext() async {
        let service = ScriptedNetworkingService { _, _ in ScriptedNetworkingService.flags(variant: "anonymous") }
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: makeProvider(service))
        XCTAssertEqual(api.getProviderStatus(), .ready)
        XCTAssertEqual(api.getClient().getBooleanDetails(key: "my-flag", defaultValue: false).variant, "anonymous")
    }

    func testShouldReturnProviderNotReadyUntilFlagsAreLoaded() async {
        let service = ScriptedNetworkingService { _, _ in ScriptedNetworkingService.flags(variant: "a", delay: 0.5) }
        let provider = makeProvider(service)
        let api = OpenFeatureAPI()
        api.setProvider(provider: provider, initialContext: ImmutableContext(targetingKey: "user"))
        await waitUntil { !service.requests.isEmpty }
        let beforeLoad = api.getClient().getBooleanDetails(key: "my-flag", defaultValue: false)
        XCTAssertEqual(beforeLoad.errorCode, .providerNotReady)
        XCTAssertEqual(beforeLoad.value, false)

        await waitUntil { provider.status == .ready }
        XCTAssertEqual(api.getClient().getBooleanDetails(key: "unknown", defaultValue: false).errorCode, .flagNotFound)
    }

    func testShouldReturnFlagNotFoundWhenServerReturnsNoFlags() async {
        let service = ScriptedNetworkingService { _, _ in .init(body: #"{"flags":[]}"#) }
        let api = OpenFeatureAPI()
        await api.setProviderAndWait(provider: makeProvider(service), initialContext: ImmutableContext(targetingKey: "user"))
        XCTAssertEqual(api.getProviderStatus(), .ready)
        XCTAssertEqual(api.getClient().getBooleanDetails(key: "my-flag", defaultValue: false).errorCode, .flagNotFound)
    }

    func testShouldEmitReadableErrorMessages() async {
        let service = ScriptedNetworkingService { key, _ in
            key == "unauthorized" ? .init(status: 401) : .init(status: 500)
        }
        for (key, code, message) in [
            ("broken", ErrorCode.general, "the OFREP API returned an unexpected HTTP status 500"),
            ("unauthorized", ErrorCode.providerFatal,
             "the OFREP API returned 401 Unauthorized, check the provider's credentials"),
        ] {
            let api = OpenFeatureAPI()
            let provider = makeProvider(service)
            let recorder = EventRecorder(provider.observe())
            await api.setProviderAndWait(provider: provider, initialContext: ImmutableContext(targetingKey: key))
            await waitUntil { !recorder.errorDetails.isEmpty }
            XCTAssertEqual(recorder.errorDetails.first??.errorCode, code)
            XCTAssertEqual(recorder.errorDetails.first??.message, message)
        }
    }
}
