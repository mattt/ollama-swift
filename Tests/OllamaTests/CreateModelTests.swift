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
                parameters: ["temperature": 0.7]
            )
        }
        #expect(result == true)
        #expect(body["model"] as? String == "mario")
        #expect(body["from"] as? String == "llama3.2")
        #expect(body["stream"] as? Bool == false)
        #expect(body["system"] as? String == "You are Mario.")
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
        #expect(Set(body.keys) == ["model", "from", "stream"])
    }

    private func create(
        _ call: (Client) async throws -> Bool
    ) async throws -> (Bool, [String: Any]) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CreateFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = Client(session: session, host: URL(string: "https://create.invalid")!)
        CreateFixtureProtocol.captured = nil
        let result = try await call(client)
        let data = try #require(CreateFixtureProtocol.captured)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return (result, body)
    }
}

private final class CreateFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var captured: Data?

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
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: Data(#"{"status":"success"}"#.utf8))
        client!.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
