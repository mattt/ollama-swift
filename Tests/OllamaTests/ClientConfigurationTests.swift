import Foundation
import Testing

@testable import Ollama

@Suite(.timeLimit(.minutes(1)))
struct ClientConfigurationTests {
    @Test(arguments: ["", "/"])
    func sendsRequestsToRoot(path: String) async throws {
        let server = StubServer(.json(#"{"version":"0.40.26"}"#))
        _ = try await server.client(path: path).version()

        #expect(try server.request().url.absoluteString == server.host.absoluteString + "/api/version")
    }

    @Test(arguments: ["/ollama", "/ollama/", "/team%20a/ollama/"])
    func keepsPathOfHost(path: String) async throws {
        let server = StubServer(.json(#"{"version":"0.40.26"}"#))
        _ = try await server.client(path: path).version()

        let base = server.host.absoluteString + path
        #expect(
            try server.request().url.absoluteString
                == base + (path.hasSuffix("/") ? "" : "/") + "api/version")
    }

    @Test
    func waitsForSlowServer() {
        let configuration = Client.default.session.configuration
        #expect(configuration.timeoutIntervalForRequest == 3600)
        #expect(configuration.httpMaximumConnectionsPerHost == 100)

        let session = URLSession(configuration: .ephemeral)
        #expect(Client(session: session, host: Client.defaultHost).session === session)
    }

    @Test
    func sendsUserAgent() async throws {
        let server = StubServer(.json(#"{"version":"0.40.26"}"#))
        _ = try await server.client(userAgent: "MyApp/1.0").version()

        #expect(try server.request().headers["User-Agent"] == "MyApp/1.0")
    }

    @Test
    func sendsHeaders() async throws {
        let server = StubServer(.json(#"{"version":"0.40.26"}"#))
        let client = server.client(
            userAgent: "MyApp/1.0", headers: ["Authorization": "Bearer key", "accept": "text/plain"])
        _ = try await client.version()

        let headers = try server.request().headers
        #expect(headers["Authorization"] == "Bearer key")
        #expect(headers["User-Agent"] == "MyApp/1.0")
        #expect(headers["Accept"] == "text/plain")
        #expect(client.headers["Authorization"] == "Bearer key")
    }

    @Test("Each request tells the URL cache to store nothing")
    func skipsCache() async throws {
        let server = StubServer(.json(#"{"version":"0.40.26"}"#))
        for headers in [[:], ["cache-control": "no-transform"], ["Cache-Control": "No-Store, no-cache"]] {
            _ = try await server.client(headers: headers).version()
        }
        #expect(
            server.requests.map { $0.headers["Cache-Control"] }
                == ["no-store", "no-store, no-transform", "No-Store, no-cache"])
    }

    @Test("Headers of a stream, of a request without a response object, and of an upload")
    func sendsHeadersWithEachRequest() async throws {
        let server = StubServer { request in
            request.method == "HEAD" ? .init(status: 404) : .lines([#"{"status":"success"}"#])
        }
        let client = server.client(headers: ["Authorization": "Bearer key"])
        try await client.pullModel("llama3.2")
        try await client.deleteModel("llama3.2")
        try await client.uploadBlob(Data("GGUF".utf8))

        #expect(server.requests.map(\.method) == ["POST", "DELETE", "HEAD", "POST"])
        #expect(server.requests.allSatisfy { $0.headers["Authorization"] == "Bearer key" })
    }

    @Test
    func rejectsInvalidUserAgent() async throws {
        let server = StubServer(.json(#"{"version":"0.40.26"}"#))
        let error = await #expect(throws: Client.Error.self) {
            try await server.client(userAgent: "MyApp\n").version()
        }
        #expect(error?.code == .invalidRequest)

        // Latin-1 characters arrive.
        _ = try await server.client(userAgent: "Café/1.0").version()
        #expect(try server.request().headers["User-Agent"] == "Café/1.0")
    }

    @Test(arguments: [
        "Bearer key\n", "Bearer key\r", "Bearer key\r\n", "a\r\nHost: example.com", "a\u{85}b",
        "\u{FEFF}Bearer key", "Bearer \u{200B}key",
    ])
    func rejectsInvalidHeader(value: String) async throws {
        let server = StubServer(.json(#"{"version":"0.40.26"}"#))
        let client = server.client(headers: ["Authorization": value])

        let error = await #expect(throws: Client.Error.self) { try await client.version() }
        #expect(error?.code == .invalidRequest)
        #expect(error?.message.contains("Authorization") == true)
        #expect(error?.message.contains("Bearer") == false)

        let streamError = await #expect(throws: Client.Error.self) {
            try await client.pullModel("llama3.2")
        }
        #expect(streamError?.code == .invalidRequest)
        #expect(server.requests.isEmpty)
    }

    @Test
    func keepsSessionOfCaller() async throws {
        let server = StubServer(.json(#"{"version":"0.40.26"}"#))
        _ = try await server.client().version()
        _ = try await server.client().version()
        #expect(server.requests.count == 2)
    }
}
