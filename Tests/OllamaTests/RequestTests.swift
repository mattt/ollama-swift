import Foundation
import Testing

@testable import Ollama

/// The JSON of each request, with the names of the fields in Ollama v0.40.26, `api/types.go`.
@Suite(.timeLimit(.minutes(1)))
struct RequestTests {
    private static let image = Data([1, 2, 3])

    /// The responses are from docs/api.md:147-160, :688-703, and :1700-1711, without the metrics.
    private let server = StubServer { request in
        switch request.path {
        case "/api/generate":
            return .json(
                #"{"model":"m","created_at":"2023-08-04T19:22:45.499127Z","response":"","done":true}"#)
        case "/api/chat":
            return .json(
                #"{"model":"m","created_at":"2023-12-12T14:13:43.416799Z","message":{"role":"assistant","content":"Hello!"},"done":true}"#
            )
        case "/api/embed":
            return .json(#"{"model":"all-minilm","embeddings":[[0.010071029,-0.0017594862]]}"#)
        case "/api/show":
            return .json(
                #"{"details":{"parent_model":"","format":"gguf","family":"llama","families":null,"parameter_size":"8B","quantization_level":"Q4_0"}}"#
            )
        case "/api/create":
            return .lines([#"{"status":"success"}"#])
        case "/v1/systemone":
            return .json(
                #"{"model":"nimble","answers":{},"usage":{"input_tokens":1,"output_tokens":1}}"#)
        default:
            return .json("404 page not found", status: 404)
        }
    }

    @Test
    func generate() async throws {
        // api/types.go:66-137
        var request = Client.GenerateRequest(model: "m", prompt: "p")
        _ = try await server.client().generate(request)

        request.suffix = "s"
        request.images = [Self.image]
        request.format = "json"
        request.options = ["seed": 1, "temperature": 0.5]
        request.system = "y"
        request.template = "t"
        request.context = [1, 2]
        request.raw = true
        request.think = .high
        request.keepAlive = .minutes(1)
        request.truncate = false
        request.shift = false
        request.logprobs = true
        request.topLogprobs = 3
        for try await _ in server.client().generateStream(request) {}

        #expect(
            server.requests.map(\.text) == [
                #"{"model":"m","prompt":"p","stream":false,"raw":false}"#,
                #"{"model":"m","prompt":"p","stream":true,"raw":true,"suffix":"s","images":["AQID"],"format":"json","options":{"seed":1,"temperature":0.5},"system":"y","template":"t","context":[1,2],"think":"high","keep_alive":"1m","truncate":false,"shift":false,"logprobs":true,"top_logprobs":3}"#,
            ])
    }

    @Test
    func generateWithParameters() async throws {
        let client = server.client()
        _ = try await client.generate(
            model: "m", prompt: "p", images: [Self.image], format: "json", options: ["seed": 1],
            system: "y", template: "t", context: [1], raw: true, think: true, keepAlive: .none)
        for try await _ in client.generateStream(
            model: "m", prompt: "p", images: [Self.image], format: "json", options: ["seed": 1],
            system: "y", template: "t", context: [1], raw: true, think: true, keepAlive: .none)
        {}

        #expect(
            server.requests.map(\.text)
                == ["false", "true"].map {
                    #"{"model":"m","prompt":"p","stream":\#($0),"raw":true,"images":["AQID"],"format":"json","options":{"seed":1},"system":"y","template":"t","context":[1],"think":true,"keep_alive":0}"#
                })
    }

    @Test
    func chat() async throws {
        // api/types.go:141-188
        var request = Client.ChatRequest(model: "m", messages: [])
        _ = try await server.client().chat(request)

        request.messages = [.user("Hi")]
        request.options = ["seed": 1]
        request.format = ["type": "object"]
        request.tools = [
            Tool<String, String>(schema: ["name": "f"]) { $0 }
        ]
        request.think = false
        request.keepAlive = .forever
        request.truncate = true
        request.shift = true
        request.logprobs = true
        request.topLogprobs = 0
        for try await _ in server.client().chatStream(request) {}

        #expect(
            server.requests.map(\.text) == [
                #"{"model":"m","messages":[],"stream":false}"#,
                #"{"model":"m","messages":[{"role":"user","content":"Hi"}],"stream":true,"options":{"seed":1},"format":{"type":"object"},"tools":[{"type":"function","function":{"name":"f"}}],"think":false,"keep_alive":-1,"truncate":true,"shift":true,"logprobs":true,"top_logprobs":0}"#,
            ])
    }

    @Test
    func chatWithParameters() async throws {
        let client = server.client()
        let tool = Tool<String, String>(schema: ["name": "f"]) { $0 }
        _ = try await client.chat(
            model: "m", messages: [.user("Hi")], options: ["seed": 1], format: "json",
            tools: [tool], think: .low, keepAlive: .seconds(5))
        for try await _ in client.chatStream(
            model: "m", messages: [.user("Hi")], options: ["seed": 1], format: "json",
            tools: [tool], think: .low, keepAlive: .seconds(5))
        {}

        #expect(
            server.requests.map(\.text)
                == ["false", "true"].map {
                    #"{"model":"m","messages":[{"role":"user","content":"Hi"}],"stream":\#($0),"options":{"seed":1},"format":"json","tools":[{"type":"function","function":{"name":"f"}}],"think":"low","keep_alive":"5s"}"#
                })
    }

    private struct InvalidTool: ToolProtocol {
        var schema: any (Codable & Sendable) { ["maximum": Double.infinity] }
    }

    @Test("A stream reports an error in the request")
    func invalidRequest() async throws {
        let client = server.client()
        let toolError = await #expect(throws: Client.Error.self) {
            for try await _ in client.chatStream(model: "m", messages: [], tools: [InvalidTool()]) {}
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

    @Test
    func embed() async throws {
        // api/types.go:787-814. The kinds of input are in server/routes.go:1158-1224.
        let client = server.client()
        _ = try await client.embed(model: "m", input: "a")
        _ = try await client.embed(model: "m", input: "")
        _ = try await client.embed(
            model: "m", inputs: ["a", "b"], truncate: false, options: ["num_ctx": 8])

        var request = Client.EmbedRequest(
            model: "m",
            inputs: [
                "a", .init(image: Self.image), .init(text: "b", image: Self.image, audio: Self.image),
                .init(audio: Self.image), .init(image: Self.image, audio: Self.image), .init(text: ""),
            ])
        request.dimensions = 128
        request.keepAlive = .hours(1)
        _ = try await client.embed(request)

        #expect(
            server.requests.map(\.text) == [
                #"{"model":"m","input":["a"],"truncate":true}"#,
                #"{"model":"m","input":[],"truncate":true}"#,
                #"{"model":"m","input":["a","b"],"truncate":false,"options":{"num_ctx":8}}"#,
                #"{"model":"m","input":["a",{"image":"AQID"},{"text":"b","image":"AQID","audio":"AQID"},{"audio":"AQID"},{"image":"AQID","audio":"AQID"},""],"truncate":true,"dimensions":128,"keep_alive":"1h"}"#,
            ])
    }

    @Test("An input requires text, an image, or audio")
    func embedInput() {
        // If the library has an initializer that needs no argument,
        // this call uses that initializer, or it does not compile.
        #expect(Client.EmbedRequest.Input().text == "no initializer in the library")
    }

    @Test
    func systemOne() async throws {
        // api/types.go:746-766
        var request = Client.SystemOneRequest(
            model: "m", state: "s", questions: ["q": .noul(instructions: "i")])
        request.images = [Self.image]
        request.keepAlive = .none
        _ = try await server.client().systemOne(request)

        #expect(
            try server.request().text
                == #"{"model":"m","state":"s","questions":{"q":{"type":"noul","instructions":"i"}},"images":["AQID"],"keep_alive":0}"#
        )
    }

    @Test
    func show() async throws {
        // api/types.go:929-943
        _ = try await server.client().showModel("m")
        var request = Client.ShowModelRequest(model: "m")
        request.verbose = true
        _ = try await server.client().showModel(request)

        #expect(server.requests.map(\.text) == [#"{"model":"m"}"#, #"{"model":"m","verbose":true}"#])
    }

    @Test
    func create() async throws {
        // api/types.go:851-918
        var request = Client.CreateModelRequest(name: "m")
        request.from = "f"
        request.files = ["b.gguf": "sha256:2", "a.gguf": "sha256:1"]
        request.draftFiles = ["d.safetensors": "sha256:3"]
        request.quantize = "nvfp4"
        request.draftQuantize = "int4"
        request.system = "y"
        request.template = "t"
        request.renderer = "r"
        request.parser = "p"
        request.parameters = ["temperature": 1]
        request.messages = [.user("Hi")]
        request.licenses = ["MIT", "Apache-2.0"]
        // The number of values makes it improbable that a random order is the correct order.
        request.capabilities = [
            .vision, .decision, .completion, .tools, .insert, .embedding, .thinking, .image, .audio, .speech,
        ]
        request.requires = "0.40.0"
        try await server.client().createModel(request)
        for try await progress in server.client().createModelStream(request) {
            #expect(progress.status == "success")
        }

        #expect(
            server.requests.map(\.text)
                == Array(
                    repeating:
                        #"{"model":"m","stream":true,"from":"f","files":{"a.gguf":"sha256:1","b.gguf":"sha256:2"},"draft_files":{"d.safetensors":"sha256:3"},"quantize":"nvfp4","draft_quantize":"int4","system":"y","template":"t","renderer":"r","parser":"p","parameters":{"temperature":1},"messages":[{"role":"user","content":"Hi"}],"license":["MIT","Apache-2.0"],"capabilities":["audio","completion","decision","embedding","image","insert","speech","thinking","tools","vision"],"requires":"0.40.0"}"#,
                    count: 2))
    }
}

extension Client.EmbedRequest.Input {
    /// The initializer that `Input()` finds if the library has none for this call.
    ///
    /// Without its parameter, this initializer would hide an `init()` of the library.
    @_disfavoredOverload
    fileprivate init(missing: Void = ()) {
        self.init(text: "no initializer in the library")
    }
}
