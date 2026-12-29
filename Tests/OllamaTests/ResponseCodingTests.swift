import Foundation
import Testing

@testable import Ollama

/// An app can create each response in its tests, and store it.
@Suite
struct ResponseCodingTests {
    private let details = Model.Details(
        format: "gguf", family: "llama", parameterSize: "8B", quantizationLevel: "Q4_K_M")
    private let date = Date(timeIntervalSinceReferenceDate: 780_000_000.123_456)

    private func check<T: Codable & Equatable>(
        _ value: T, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let decoded = try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
        #expect(decoded == value, sourceLocation: sourceLocation)
    }

    @Test
    func generate() throws {
        var response = Client.GenerateResponse(
            model: "llama3.2", createdAt: date, response: "Hello", done: true, context: [1, 2])
        response.totalDuration = .nanoseconds(5_043_500_667)
        response.promptEvalCachedCount = 0
        try check(response)
    }

    @Test
    func chat() throws {
        var response = Client.ChatResponse(
            model: "llama3.2", createdAt: date, message: .assistant("Hello"), done: false)
        response.evalDuration = .seconds(2)
        try check(response)
    }

    @Test
    func embed() throws {
        var response = Client.EmbedResponse(model: "all-minilm", embeddings: [[0.5, -0.25]])
        response.loadDuration = .milliseconds(1)
        try check(response)
    }

    @Test
    func lists() throws {
        try check(
            Client.ListModelsResponse(models: [
                .init(
                    name: "llama3.2:latest", model: "llama3.2:latest", modifiedAt: date, size: 1,
                    digest: "abc", details: details)
            ]))
        try check(
            Client.ListRunningModelsResponse(models: [
                .init(
                    name: "llama3.2:latest", model: "llama3.2:latest", size: 1, digest: "abc",
                    details: details, expiresAt: date, sizeVRAM: 1)
            ]))
    }

    @Test
    func showAndVersion() throws {
        try check(
            Client.ShowModelResponse(
                modelfile: "FROM llama3.2", parameters: nil, template: "{{ .Prompt }}",
                details: details, info: ["general.architecture": "llama"],
                capabilities: [.completion]))
        try check(Client.VersionResponse(version: "0.40.26"))
    }
}
