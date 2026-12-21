import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

@testable import Ollama

@MainActor
@Suite(.serialized)
struct CreateModelTests {
    @Test
    func sendsModelFromAndStreamFalse() async throws {
        let (result, body) = try await create { client in
            try await client.createModel(
                name: "mario",
                from: "llama3.2",
                system: "You are Mario.",
                template: "{{ .Prompt }}",
                parameters: ["temperature": 0.7],
                messages: [
                    .user("Who are you?"),
                    .assistant("It's-a me, Mario!"),
                ]
            )
        }
        #expect(result == true)
        #expect(CreateFixtureProtocol.capturedMethod == "POST")
        #expect(body["model"] as? String == "mario")
        #expect(body["from"] as? String == "llama3.2")
        #expect(body["stream"] as? Bool == false)
        #expect(body["system"] as? String == "You are Mario.")
        #expect(body["template"] as? String == "{{ .Prompt }}")
        let messages = try #require(body["messages"] as? [[String: Any]])
        try #require(messages.count == 2)
        #expect(messages[0]["role"] as? String == "user")
        #expect(messages[0]["content"] as? String == "Who are you?")
        #expect(messages[1]["role"] as? String == "assistant")
        #expect(messages[1]["content"] as? String == "It's-a me, Mario!")
        let parameters = body["parameters"] as? [String: Any]
        #expect(parameters?["temperature"] as? Double == 0.7)
        #expect(body["name"] == nil)
        #expect(body["modelfile"] == nil)
        #expect(body["path"] == nil)
    }

    @Test
    func omitsOptionalFieldsWhenNil() async throws {
        let (result, body) = try await create { client in
            try await client.createModel(name: "mario", from: "llama3.2")
        }
        #expect(result == true)
        #expect(CreateFixtureProtocol.capturedMethod == "POST")
        #expect(Set(body.keys) == ["model", "from", "stream"])
    }

    @Test
    func returnsFalseWhenServerRejectsRequest() async throws {
        let (result, body) = try await create(statusCode: 400) { client in
            try await client.createModel(name: "mario", from: "llama3.2")
        }
        #expect(result == false)
        #expect(CreateFixtureProtocol.capturedMethod == "POST")
        #expect(body["model"] as? String == "mario")
    }

    private func create(
        statusCode: Int = 200,
        _ call: (Client) async throws -> Bool
    ) async throws -> (Bool, [String: Any]) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CreateFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = Client(session: session, host: URL(string: "https://create.invalid")!)
        CreateFixtureProtocol.captured = nil
        CreateFixtureProtocol.capturedMethod = nil
        CreateFixtureProtocol.statusCode = statusCode
        let result = try await call(client)
        let data = try #require(CreateFixtureProtocol.captured)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return (result, body)
    }
}

private final class CreateFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var captured: Data?
    nonisolated(unsafe) static var capturedMethod: String?
    nonisolated(unsafe) static var statusCode = 200

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            var collected = Data()
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                collected.append(buffer, count: count)
            }
            stream.close()
            data = collected
        }
        if request.url?.path == "/api/create" {
            Self.captured = data
            Self.capturedMethod = request.httpMethod
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: Self.statusCode, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let payload =
            Self.statusCode == 200
            ? #"{"status":"success"}"#
            : #"{"error":"invalid model name"}"#
        client!.urlProtocol(self, didLoad: Data(payload.utf8))
        client!.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
