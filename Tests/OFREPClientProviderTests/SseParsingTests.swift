import Foundation
import Testing
import OpenFeature
@testable import OFREPClientProvider

@Suite struct EventStreamParsingTests {
    private func decode(_ json: String) throws -> OfrepEvaluationResponse {
        let dto = try JSONDecoder().decode(EvaluationResponseDTO.self, from: Data(json.utf8))
        return OfrepEvaluationResponse.fromEvaluationResponseDTO(dto: dto)
    }

    @Test func parsesEventStreams() throws {
        let response = try decode("""
        {"flags": [], "eventStreams": [
          {"type": "sse", "url": "https://sse.example.com/s", "inactivityDelaySec": 30},
          {"type": "sse", "endpoint": {"origin": "https://proxy.example.com", "requestUri": "/s?c=1"}}
        ]}
        """)
        #expect(response.eventStreams == [
            EventStream(type: "sse", url: "https://sse.example.com/s", inactivityDelaySec: 30),
            EventStream(type: "sse", endpoint: .init(origin: "https://proxy.example.com", requestUri: "/s?c=1")),
        ])
    }

    @Test func absentEventStreamsIsNil() throws {
        #expect(try decode(#"{"flags": []}"#).eventStreams == nil)
    }

    @Test func malformedEntriesDoNotFailTheFlags() throws {
        let response = try decode("""
        {"flags": [{"key": "f", "value": true}],
         "eventStreams": [42, {"type": 5, "endpoint": {}},
                          {"type": "sse", "url": "https://sse.example.com/s", "inactivityDelaySec": "x"}]}
        """)
        #expect(response.flags.count == 1)
        #expect(response.eventStreams == [
            EventStream(type: nil),
            EventStream(type: nil),
            EventStream(type: "sse", url: "https://sse.example.com/s"),
        ])
        let resolved = response.eventStreams?.compactMap { $0.resolvedSseURL(baseURL: nil) }
        #expect(resolved == [URL(string: "https://sse.example.com/s")!])
    }

    @Test func eventStreamsThatAreNotAnArrayFailTheResponse() {
        #expect(throws: DecodingError.self) {
            try decode(#"{"flags": [{"key": "f", "value": true}], "eventStreams": "nope"}"#)
        }
    }
}

@Suite struct EventStreamURLTests {
    let base = URL(string: "http://localhost:1031/some/path")

    @Test func usesURLAsIs() {
        let stream = EventStream(type: "sse", url: "https://sse.example.com/s?token=abc")
        #expect(stream.resolvedSseURL(baseURL: base)?.absoluteString == "https://sse.example.com/s?token=abc")
    }

    @Test func buildsURLFromEndpointOrigin() {
        let stream = EventStream(type: "sse", endpoint: .init(origin: "https://proxy.example.com/", requestUri: "/s?c=1"))
        #expect(stream.resolvedSseURL(baseURL: base)?.absoluteString == "https://proxy.example.com/s?c=1")
    }

    @Test func fallsBackToOFREPOrigin() {
        let stream = EventStream(type: "sse", endpoint: .init(origin: nil, requestUri: "/sse?c=1"))
        #expect(stream.resolvedSseURL(baseURL: base)?.absoluteString == "http://localhost:1031/sse?c=1")
    }

    @Test func ignoresUnknownTypes() {
        #expect(EventStream(type: "websocket", url: "https://ws.example.com").resolvedSseURL(baseURL: base) == nil)
        #expect(EventStream(type: nil, url: "https://sse.example.com").resolvedSseURL(baseURL: base) == nil)
    }

    @Test func ignoresUnresolvableEntries() {
        #expect(EventStream(type: "sse").resolvedSseURL(baseURL: base) == nil)
        #expect(EventStream(type: "sse", url: "/relative").resolvedSseURL(baseURL: base) == nil)
        #expect(EventStream(type: "sse", url: "ftp://sse.example.com").resolvedSseURL(baseURL: base) == nil)
    }
}

@Suite struct SseQueryParameterTests {
    let url = URL(string: "http://localhost:1031/ofrep/v1/evaluate/flags")!

    @Test func addsNothingWithoutMetadata() {
        #expect(OfrepAPI.withSseMetadata(url, nil) == url)
        #expect(OfrepAPI.withSseMetadata(url, SseRefetchMetadata(etag: nil, lastModified: nil)) == url)
    }

    @Test func encodesMetadata() {
        let result = OfrepAPI.withSseMetadata(
            url, SseRefetchMetadata(etag: "\"abc\"", lastModified: "2026-02-20T21:28:18+01:00"))
        #expect(result.absoluteString == "http://localhost:1031/ofrep/v1/evaluate/flags"
            + "?flagConfigEtag=%22abc%22&flagConfigLastModified=2026-02-20T21:28:18%2B01:00")
    }

    @Test func postSendsMetadataAsQueryParameters() async throws {
        let network = RecordingNetworkingService(body: SseFixtures.body())
        let api = OfrepAPI(networkingService: network, options: OfrepProviderOptions(endpoint: SseFixtures.endpoint))
        _ = try await api.postBulkEvaluateFlags(
            context: SseFixtures.context, etag: "\"e\"", sseMetadata: SseRefetchMetadata(etag: "x", lastModified: "1"))
        let request = try #require(network.requests.first)
        #expect(request.queryValue("flagConfigEtag") == "x")
        #expect(request.queryValue("flagConfigLastModified") == "1")
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == "\"e\"")
        #expect(request.url?.path == "/ofrep/v1/evaluate/flags")
    }
}

@Suite struct SseEventParserTests {
    @Test func defaultParserReadsOFREPPayload() throws {
        let event = try DefaultSseEventParser().parse(SseMessage(
            data: #"{"type": "refetchEvaluation", "etag": "\"abc\"", "lastModified": 1771622898}"#))
        #expect(event == OfrepSseEvent(type: "refetchEvaluation", etag: "\"abc\"", lastModified: "1771622898"))
    }

    @Test func defaultParserAcceptsStringLastModified() throws {
        let event = try DefaultSseEventParser().parse(SseMessage(
            data: #"{"type": "refetchEvaluation", "lastModified": "2026-02-20T21:28:18Z"}"#))
        #expect(event?.lastModified == "2026-02-20T21:28:18Z")
        #expect(event?.etag == nil)
    }

    @Test func defaultParserRejectsInvalidPayloads() {
        #expect(throws: (any Error).self) { try DefaultSseEventParser().parse(SseMessage(data: "not json")) }
        #expect(throws: (any Error).self) { try DefaultSseEventParser().parse(SseMessage(data: #"{"etag": "x"}"#)) }
    }

    @Test func customParserCanUnwrapAVendorEnvelope() throws {
        let message = SseMessage(id: "ably-1", data: """
        {"id": "ably-1", "name": "update", "data": "{\\"type\\":\\"refetchEvaluation\\",\\"etag\\":\\"e2\\"}"}
        """)
        #expect(try EnvelopeSseEventParser().parse(message) == OfrepSseEvent(type: "refetchEvaluation", etag: "e2"))
    }
}

/// An Ably-style parser: the OFREP payload is nested, as a JSON string or object, under `data`.
struct EnvelopeSseEventParser: SseEventParser {
    func parse(_ message: SseMessage) throws -> OfrepSseEvent? {
        guard let envelope = try JSONSerialization.jsonObject(with: Data(message.data.utf8)) as? [String: Any],
              let inner = envelope["data"] else {
            return nil
        }
        let json = try (inner as? String).map { Data($0.utf8) } ?? JSONSerialization.data(withJSONObject: inner)
        return try OfrepSseEvent.decode(json: json)
    }
}
