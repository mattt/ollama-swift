import Foundation
import Testing

@testable import Ollama

@Suite
struct EmbedResponseTests {
    @Test
    func decodesResponseWithoutMetrics() throws {
        let json = #"{"model":"m","embeddings":[]}"#

        let response = try JSONDecoder().decode(Client.EmbedResponse.self, from: Data(json.utf8))

        #expect(response.embeddings.rawValue.isEmpty)
        #expect(response.totalDuration == nil)
        #expect(response.loadDuration == nil)
        #expect(response.promptEvalCount == nil)
    }

    @Test
    func decodesResponseWithMetrics() throws {
        let json = """
            {
                "model": "m",
                "embeddings": [[0.5, -0.5]],
                "total_duration": 14143917,
                "load_duration": 1019500,
                "prompt_eval_count": 8
            }
            """

        let response = try JSONDecoder().decode(Client.EmbedResponse.self, from: Data(json.utf8))

        #expect(response.embeddings.rawValue == [[0.5, -0.5]])
        #expect(response.totalDuration == .nanoseconds(14_143_917))
        #expect(response.loadDuration == .nanoseconds(1_019_500))
        #expect(response.promptEvalCount == 8)
    }
}
