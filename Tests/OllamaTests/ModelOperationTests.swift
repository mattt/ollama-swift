import Foundation
import Testing

@testable import Ollama

@Suite(.timeLimit(.minutes(1)))
struct ModelOperationTests {
    /// The lines that ollama v0.40.26 sends for a pull:
    /// server/images.go:1223-1344 and server/download.go:490-495.
    /// The server omits `completed` when it is zero.
    private let pull = [
        #"{"status":"pulling manifest"}"#,
        #"{"status":"pulling dde5aa3fc5ff","digest":"sha256:dde5aa3fc5ffc17176b5e8bdc82f587b24b2678c6c66101bf7da77af9f7ccdff","total":2019377376}"#,
        #"{"status":"pulling dde5aa3fc5ff","digest":"sha256:dde5aa3fc5ffc17176b5e8bdc82f587b24b2678c6c66101bf7da77af9f7ccdff","total":2019377376,"completed":504844344}"#,
        #"{"status":"verifying sha256 digest"}"#,
        #"{"status":"writing manifest"}"#,
        #"{"status":"success"}"#,
    ]

    @Test
    func pullReportsProgress() async throws {
        let server = StubServer(.lines(pull))

        var progress: [Client.ProgressResponse] = []
        for try await update in server.client().pullModelStream("llama3.2") {
            progress.append(update)
        }

        #expect(
            progress.map(\.status) == [
                "pulling manifest", "pulling dde5aa3fc5ff", "pulling dde5aa3fc5ff",
                "verifying sha256 digest", "writing manifest", "success",
            ])
        #expect(progress.map(\.fractionCompleted) == [nil, 0, 0.25, nil, nil, nil])
        #expect(progress[1].total == 2_019_377_376)
        #expect(progress[1].completed == nil)
        #expect(progress[2].completed == 504_844_344)

        let request = try server.request()
        #expect(request.method == "POST")
        #expect(request.path == "/api/pull")
        #expect(request.json["model"] as? String == "llama3.2")
        #expect(request.json["stream"] as? Bool == true)
        #expect(request.json["insecure"] as? Bool == false)
        #expect(request.json["name"] == nil)
    }

    @Test
    func pullWaitsForSuccess() async throws {
        let server = StubServer(.lines(pull))
        try await server.client().pullModel("llama3.2")
        #expect(server.requests.count == 1)
    }

    @Test
    func pullThrowsErrorInStream() async throws {
        // A failed pull has status 200, because the server sends "pulling manifest" first.
        let server = StubServer(
            .lines([
                #"{"status":"pulling manifest"}"#,
                #"{"error":"pull model manifest: file does not exist"}"#,
            ]))

        let error = await #expect(throws: Client.Error.self) {
            try await server.client().pullModel("missing")
        }
        #expect(error?.code == .serverError)
        #expect(error?.message == "pull model manifest: file does not exist")
    }

    @Test
    func pullThrowsWhenStreamIsIncomplete() async throws {
        let server = StubServer(.lines(Array(pull.dropLast())))

        let error = await #expect(throws: Client.Error.self) {
            try await server.client().pullModel("llama3.2")
        }
        #expect(error?.code == .incompleteStream)
    }

    @Test
    func createIsIncompleteAfterSuccessOfPull() async throws {
        // When the source model is not local, the server pulls it first,
        // and sends the "success" of the pull before it creates the model.
        let server = StubServer(.lines(pull + [#"{"status":"writing manifest"}"#]))

        let error = await #expect(throws: Client.Error.self) {
            try await server.client().createModel(name: "mario", from: "llama3.2")
        }
        #expect(error?.code == .incompleteStream)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelledPullThrows() async throws {
        let server = StubServer(.lines(Array(pull.prefix(2)), staysOpen: true))
        let client = server.client()

        let task = Task { try await client.pullModel("llama3.2") }
        while server.requests.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        while server.stoppedCount == 0 { try await Task.sleep(for: .milliseconds(1)) }
    }

    @Test
    func pushSendsModel() async throws {
        let server = StubServer(
            .lines([#"{"status":"retrieving manifest"}"#, #"{"status":"success"}"#]))
        try await server.client().pushModel("mattt/mario:latest", insecure: true)

        let request = try server.request()
        #expect(request.path == "/api/push")
        #expect(request.json["model"] as? String == "mattt/mario:latest")
        #expect(request.json["insecure"] as? Bool == true)
    }

    @Test("Ollama v0.35.0 answers without a body")
    func copyWithoutBody() async throws {
        let server = StubServer(.json(""))
        let result = try await server.client().copyModel(source: "llama3.2", destination: "backup")

        #expect(result.status == "success")
    }

    @Test
    func copyReturnsWarning() async throws {
        // ollama v0.40.26, server/images.go:988
        let server = StubServer(.json(#"{"status":"Warning: discarded mlx (not pulled locally); copy contains ggml"}"#))
        let result = try await server.client().copyModel(source: "llama3.2", destination: "backup")

        #expect(result.status == "Warning: discarded mlx (not pulled locally); copy contains ggml")
        #expect(
            try server.request().json as? [String: String]
                == ["source": "llama3.2", "destination": "backup"])
    }

    @Test
    func deleteAcceptsEmptyBody() async throws {
        // ollama v0.40.26, server/routes.go:1766-1777, writes no body.
        let server = StubServer(StubServer.Response(status: 200))
        try await server.client().deleteModel("llama3.2")

        let request = try server.request()
        #expect(request.method == "DELETE")
        #expect(request.path == "/api/delete")
        #expect(request.json as? [String: String] == ["model": "llama3.2"])
    }

    @Test
    func deleteThrowsErrorFromServer() async throws {
        // ollama v0.40.26, server/routes.go:1762
        let server = StubServer(.json(#"{"error":"model 'llama3.2' not found"}"#, status: 404))

        let error = await #expect(throws: Client.Error.self) {
            try await server.client().deleteModel("llama3.2")
        }
        #expect(error?.statusCode == 404)
        #expect(error?.message == "model 'llama3.2' not found")
    }
}
