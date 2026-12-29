import Foundation
import Testing

@testable import Ollama

@Suite
struct ListModelsResponseTests {
    private let details = """
        {"parent_model":"","format":"gguf","family":"llama","families":["llama"],"parameter_size":"8B","quantization_level":"Q4_K_M"}
        """

    @Test
    func decodesCapabilitiesFromTags() throws {
        let json = """
            {"models":[{"name":"llama3.1:8b","model":"llama3.1:8b","modified_at":"2025-01-01T00:00:00Z","size":4920753328,"digest":"abc123","details":\(details),"capabilities":["completion","tools"]}]}
            """
        let response = try JSONDecoder().decode(
            Client.ListModelsResponse.self, from: Data(json.utf8))

        let model = try #require(response.models.first)
        #expect(model.capabilities == [.completion, .tools])
    }

    @Test
    func capabilitiesAreNilWhenMissing() throws {
        let json = """
            {"models":[{"name":"llama3.1:8b","model":"llama3.1:8b","modified_at":"2025-01-01T00:00:00Z","size":4920753328,"digest":"abc123","details":\(details)}]}
            """
        let response = try JSONDecoder().decode(
            Client.ListModelsResponse.self, from: Data(json.utf8))

        #expect(response.models.first?.capabilities == nil)
    }

    @Test
    func decodesContextLengthFromPs() throws {
        let json = """
            {"models":[{"name":"llama3.1:8b","model":"llama3.1:8b","size":5137025024,"digest":"abc123","details":\(details),"expires_at":"2025-01-01T00:05:00Z","size_vram":5137025024,"context_length":8192}]}
            """
        let response = try JSONDecoder().decode(
            Client.ListRunningModelsResponse.self, from: Data(json.utf8))

        #expect(response.models.first?.contextLength == 8192)
    }

    @Test
    func contextLengthIsNilWhenMissing() throws {
        let json = """
            {"models":[{"name":"llama3.1:8b","model":"llama3.1:8b","size":5137025024,"digest":"abc123","details":\(details),"expires_at":"2025-01-01T00:05:00Z","size_vram":5137025024}]}
            """
        let response = try JSONDecoder().decode(
            Client.ListRunningModelsResponse.self, from: Data(json.utf8))

        #expect(response.models.first?.contextLength == nil)
    }

    /// The example responses of the documentation: docs/api.md:1371-1405 and :1784-1810
    @Test
    func decodesDatesAndIdentifiers() throws {
        let tags = """
            {"models":[{"name":"deepseek-r1:latest","model":"deepseek-r1:latest","modified_at":"2025-05-10T08:06:48.639712648-07:00","size":4683075271,"digest":"0a8c266910232fd3291e71e5ba1e058cc5af9d411192cf88b6d30e92b6e73163","details":{"parent_model":"","format":"gguf","family":"qwen2","families":["qwen2"],"parameter_size":"7.6B","quantization_level":"Q4_K_M"}}]}
            """
        let model = try #require(
            try JSONDecoder().decode(Client.ListModelsResponse.self, from: Data(tags.utf8)).models.first)
        #expect(model.model == "deepseek-r1:latest")
        #expect(model.modifiedAt == Date(rfc3339: "2025-05-10T15:06:48.639712648Z"))

        let ps = """
            {"models":[{"name":"mistral:latest","model":"mistral:latest","size":5137025024,"digest":"2ae6f6dd7a3dd734790bbbf58b8909a606e0e7e97e94b7604e0aa7ae4490e6d8","details":{"parent_model":"","format":"gguf","family":"llama","families":null,"parameter_size":"7.2B","quantization_level":"Q4_0"},"expires_at":"2024-06-04T14:38:31.83753-07:00","size_vram":5137025024}]}
            """
        let running = try #require(
            try JSONDecoder().decode(Client.ListRunningModelsResponse.self, from: Data(ps.utf8)).models.first)
        #expect(running.model == "mistral:latest")
        #expect(running.expiresAt == Date(rfc3339: "2024-06-04T21:38:31.83753Z"))
        #expect(running.details.families == nil)
    }

    @Test("JSON that version 1.9.3 encoded")
    func decodesModelWithoutIdentifier() throws {
        let json = #"""
            {"models":[{"name":"llama3.2:latest","modified_at":"2025-05-04T17:37:44.706015396-07:00","size":2019393189,"digest":"a80c4f17","details":{"format":"gguf","family":"llama","parameter_size":"3.2B","quantization_level":"Q4_K_M"}}]}
            """#
        let response = try JSONDecoder().decode(
            Client.ListModelsResponse.self, from: Data(json.utf8))

        #expect(response.models.first?.name == "llama3.2:latest")
        #expect(response.models.first?.model == "llama3.2:latest")
        #expect(response.models.first?.size == 2_019_393_189)
    }
}
