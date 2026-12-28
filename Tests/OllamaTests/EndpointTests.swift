import Foundation
import Testing

@testable import Ollama

/// The method, the path, and the parameters of each function that sends a request.
@Suite(.timeLimit(.minutes(1)))
struct EndpointTests {
    private static let detailsJSON =
        #"{"parent_model":"p","format":"gguf","family":"llama","families":["llama","clip"],"parameter_size":"8B","quantization_level":"Q4_0"}"#

    /// server/routes.go:2452-2490
    @Test
    func methodAndPathOfEachEndpoint() async throws {
        let server = StubServer { request in
            switch request.path {
            case "/api/tags", "/api/ps": return .json(#"{"models":[]}"#)
            case "/api/version": return .json(#"{"version":"0.40.26"}"#)
            case "/api/generate":
                return .json(#"{"model":"m","created_at":"2023-08-04T19:22:45Z","response":"","done":true}"#)
            case "/api/chat":
                return .json(
                    #"{"model":"m","created_at":"2023-08-04T19:22:45Z","message":{"role":"assistant","content":""},"done":true}"#)
            case "/api/embed": return .json(#"{"model":"m","embeddings":[]}"#)
            case "/api/show": return .json(#"{"details":\#(Self.detailsJSON)}"#)
            case "/v1/systemone":
                return .json(#"{"model":"m","answers":{},"usage":{"input_tokens":1,"output_tokens":1}}"#)
            case "/api/web_search": return .json(#"{"results":[]}"#)
            case "/api/web_fetch": return .json(#"{"title":"","content":""}"#)
            default: return .json(#"{"status":"success"}"#)
            }
        }
        let client = server.client()
        _ = try await client.listModels()
        _ = try await client.listRunningModels()
        _ = try await client.version()
        _ = try await client.generate(model: "m", prompt: "")
        for try await _ in client.generateStream(model: "m", prompt: "") {}
        _ = try await client.chat(model: "m", messages: [])
        for try await _ in client.chatStream(model: "m", messages: []) {}
        _ = try await client.embed(model: "m", input: "a")
        _ = try await client.showModel("m")
        _ = try await client.systemOne(model: "m", state: "s", questions: [:])
        _ = try await client.webSearch("a")
        _ = try await client.webFetch("a")
        try await client.createModel(name: "m", from: "f")
        try await client.copyModel(source: "a", destination: "b")
        try await client.pullModel("m")
        for try await _ in client.pullModelStream("m") {}
        try await client.pushModel("m")
        for try await _ in client.pushModelStream("m") {}

        #expect(
            server.requests.map { "\($0.method) \($0.path)" } == [
                "GET /api/tags", "GET /api/ps", "GET /api/version", "POST /api/generate",
                "POST /api/generate", "POST /api/chat", "POST /api/chat", "POST /api/embed",
                "POST /api/show", "POST /v1/systemone", "POST /api/web_search", "POST /api/web_fetch",
                "POST /api/create", "POST /api/copy", "POST /api/pull", "POST /api/pull",
                "POST /api/push", "POST /api/push",
            ])
        #expect(server.requests.prefix(3).allSatisfy { $0.body.isEmpty })
        #expect(server.requests.allSatisfy { $0.headers["Accept"] == "application/json" })
        #expect(
            server.requests.dropFirst(3).allSatisfy { $0.headers["Content-Type"] == "application/json" })
    }

    @Test
    func insecureIsForwarded() async throws {
        let server = StubServer(.lines([#"{"status":"success"}"#]))
        let client = server.client()
        try await client.pullModel("m")
        try await client.pushModel("m")
        for try await _ in client.pullModelStream("m") {}
        for try await _ in client.pushModelStream("m") {}
        try await client.pullModel("m", insecure: true)
        try await client.pushModel("m", insecure: true)
        for try await _ in client.pullModelStream("m", insecure: true) {}
        for try await _ in client.pushModelStream("m", insecure: true) {}

        #expect(
            server.requests.map { $0.json["insecure"] as? Bool }
                == [false, false, false, false, true, true, true, true])
    }

    @Test
    func embedForwardsParametersAndKeepsMedia() async throws {
        let server = StubServer(.json(#"{"model":"m","embeddings":[]}"#))
        let client = server.client()
        _ = try await client.embed(model: "m", input: "a", truncate: false, options: ["num_ctx": 8])
        _ = try await client.embed(
            .init(
                model: "m",
                inputs: [.init(text: "a", image: Data([1])), .init(text: "a", audio: Data([1]))]))

        #expect(
            server.requests.map(\.text) == [
                #"{"model":"m","input":["a"],"truncate":false,"options":{"num_ctx":8}}"#,
                #"{"model":"m","input":[{"text":"a","image":"AQ=="},{"text":"a","audio":"AQ=="}],"truncate":true}"#,
            ])
    }

    @Test
    func defaultParameters() async throws {
        let server = StubServer { request in
            request.path == "/api/embed"
                ? .json(#"{"model":"m","embeddings":[]}"#)
                : request.path == "/api/generate"
                    ? .json(#"{"model":"m","created_at":"2023-08-04T19:22:45Z","response":"","done":true}"#)
                    : .json(
                        #"{"model":"m","created_at":"2023-08-04T19:22:45Z","message":{"role":"assistant","content":""},"done":true}"#)
        }
        let client = server.client()
        _ = try await client.generate(model: "m", prompt: "p")
        for try await _ in client.generateStream(model: "m", prompt: "p") {}
        _ = try await client.chat(model: "m", messages: [])
        for try await _ in client.chatStream(model: "m", messages: []) {}
        _ = try await client.embed(model: "m", inputs: ["a"])

        #expect(
            server.requests.map(\.text) == [
                #"{"model":"m","prompt":"p","stream":false,"raw":false}"#,
                #"{"model":"m","prompt":"p","stream":true,"raw":false}"#,
                #"{"model":"m","messages":[],"stream":false}"#,
                #"{"model":"m","messages":[],"stream":true}"#,
                #"{"model":"m","input":["a"],"truncate":true}"#,
            ])
    }

    @Test
    func systemOneForwardsParameters() async throws {
        let server = StubServer(
            .json(#"{"model":"m","answers":{},"usage":{"input_tokens":1,"output_tokens":1}}"#))
        _ = try await server.client().systemOne(
            model: "m", state: ["a", "b"],
            questions: ["q": .noul(instructions: "i", criteria: .init(whenTrue: "t"))],
            images: [Data([1])], keepAlive: .forever)

        #expect(
            try server.request().text
                == #"{"model":"m","state":["a","b"],"questions":{"q":{"type":"noul","instructions":"i","criteria":{"true":"t"}}},"images":["AQ=="],"keep_alive":-1}"#
        )
    }

    private struct OrderedTool: ToolProtocol {
        let schema: any (Codable & Sendable)
    }

    @Test
    func otherToolKeepsItsOrder() async throws {
        let server = StubServer(
            .json(
                #"{"model":"m","created_at":"2023-08-04T19:22:45Z","message":{"role":"assistant","content":""},"done":true}"#))
        let keys = ["q", "w", "e", "r", "t", "y"]
        let schema = Value.Object(keys.map { ($0, 1) })
        _ = try await server.client().chat(model: "m", messages: [], tools: [OrderedTool(schema: schema)])

        #expect(try server.request().text.contains(#""tools":[{"q":1,"w":1,"e":1,"r":1,"t":1,"y":1}]"#))
    }

    @MainActor
    @Test
    func decodesOutsideTheMainActor() async throws {
        struct Probe: Decodable, Sendable {
            let isMain: Bool
            init(from decoder: Decoder) { isMain = Thread.isMainThread }
        }
        let probe: Probe = try await StubServer(.json("{}")).client().fetch(.get, "/api/version")
        #expect(!probe.isMain)
    }

    @Test
    func configuration() async throws {
        #expect(Client.defaultHost.absoluteString == "http://localhost:11434")

        let server = StubServer(.json(#"{"models":[]}"#))
        _ = try await server.client(userAgent: "A", headers: ["User-Agent": "B"]).listModels()
        #expect(try server.request().headers["User-Agent"] == "B")
    }

    @Test
    func fileIsNotUploadedAgain() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data("GGUF".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let server = StubServer(.init(status: 200))
        _ = try await server.client().uploadBlob(contentsOf: url)
        #expect(server.requests.map(\.method) == ["HEAD"])
    }
}
