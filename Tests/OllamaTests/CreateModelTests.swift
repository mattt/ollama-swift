import Foundation
import Testing

@testable import Ollama

@Suite(.timeLimit(.minutes(1)))
struct CreateModelTests {
    @Test
    func sendsModelAndOptions() async throws {
        let server = StubServer(.lines([#"{"status":"success"}"#]))
        try await server.client().createModel(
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

        let request = try server.request()
        #expect(request.method == "POST")
        #expect(request.path == "/api/create")
        #expect(
            Set(request.json.keys)
                == ["model", "from", "stream", "system", "template", "messages", "parameters"])
        #expect(request.json["model"] as? String == "mario")
        #expect(request.json["from"] as? String == "llama3.2")
        #expect(request.json["system"] as? String == "You are Mario.")
        #expect(request.json["template"] as? String == "{{ .Prompt }}")
        #expect((request.json["parameters"] as? [String: Any])?["temperature"] as? Double == 0.7)
        #expect(
            request.json["messages"] as? [[String: String]] == [
                ["role": "user", "content": "Who are you?"],
                ["role": "assistant", "content": "It's-a me, Mario!"],
            ])
    }

    @Test
    func omitsOptionalFieldsWhenNil() async throws {
        let server = StubServer(.lines([#"{"status":"success"}"#]))
        try await server.client().createModel(name: "mario", from: "llama3.2")

        #expect(try Set(server.request().json.keys) == ["model", "from", "stream"])
    }

    @Test
    func throwsErrorFromServer() async throws {
        // ollama v0.40.26, server/create.go:45
        let server = StubServer(
            .json(#"{"error":"neither 'from' or 'files' was specified"}"#, status: 400))

        let error = await #expect(throws: Client.Error.self) {
            try await server.client().createModel(name: "mario", from: "")
        }
        #expect(error?.statusCode == 400)
        #expect(error?.message == "neither 'from' or 'files' was specified")
    }
}
