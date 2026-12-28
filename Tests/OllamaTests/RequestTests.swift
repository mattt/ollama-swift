import Foundation
import Testing

@testable import Ollama

@Suite(.timeLimit(.minutes(1)))
struct RequestTests {
    private struct InvalidTool: ToolProtocol {
        var schema: any (Codable & Sendable) { ["maximum": Double.infinity] }
    }

    @Test("A stream reports an error in the request")
    func invalidRequest() async throws {
        let server = StubServer(.json("{}"))
        let client = server.client()
        let toolError = await #expect(throws: Client.Error.self) {
            for try await _ in try client.chatStream(model: "m", messages: [], tools: [InvalidTool()]) {}
        }
        #expect(toolError?.code == .invalidRequest)
        #expect(toolError?.underlyingError is EncodingError)
        let error = await #expect(throws: Client.Error.self) {
            for try await _ in client.generateStream(
                model: "m", prompt: "p", options: ["temperature": .double(.nan)])
            {}
        }
        #expect(error?.code == .invalidRequest)
        #expect(server.requests.isEmpty)
    }
}
