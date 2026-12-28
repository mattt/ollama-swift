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
    func sendsUserAgent() async throws {
        let server = StubServer(.json(#"{"version":"0.40.26"}"#))
        _ = try await server.client(userAgent: "MyApp/1.0").version()

        #expect(try server.request().headers["User-Agent"] == "MyApp/1.0")
    }

    @Test("Each request tells the URL cache to store nothing")
    func skipsCache() async throws {
        let server = StubServer(.json(#"{"version":"0.40.26"}"#))
        _ = try await server.client().version()
        #expect(try server.request().headers["Cache-Control"] == "no-store")
    }
}
