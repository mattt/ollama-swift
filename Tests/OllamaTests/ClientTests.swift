import Foundation
import Testing

@testable import Ollama

/// The configuration of the live tests.
///
/// The live tests run models, so they run only when you set `OLLAMA_TEST_HOST`,
/// such as `http://127.0.0.1:11434`.
/// The server must have the models.
private enum Live {
    private static func variable(_ name: String) -> String? {
        ProcessInfo.processInfo.environment[name]
    }

    static let host = variable("OLLAMA_TEST_HOST").flatMap(URL.init(string:))

    /// A model with the capabilities `completion`, `vision`, `tools`, and `thinking`.
    static let chatModel = Model.ID(rawValue: variable("OLLAMA_TEST_CHAT_MODEL") ?? "qwen3.5:0.8b")!

    /// A model with the capability `embedding`.
    static let embedModel = Model.ID(rawValue: variable("OLLAMA_TEST_EMBED_MODEL") ?? "all-minilm")!

    /// A model with the capability `insert`.
    static let insertModel = Model.ID(
        rawValue: variable("OLLAMA_TEST_INSERT_MODEL") ?? "qwen2.5-coder:0.5b")!

    /// A model with the capability `decision`.
    static let decisionModel = Model.ID(
        rawValue: variable("OLLAMA_TEST_DECISION_MODEL") ?? "tev1:0.8b")!

    /// Options that give the same response each time.
    static let options: [String: Value] = ["temperature": 0, "seed": 1, "num_predict": 512]
}

@Suite(
    .serialized,
    .enabled(if: Live.host != nil, "Set OLLAMA_TEST_HOST to run the live tests"),
    .timeLimit(.minutes(5))
)
struct ClientTests {
    let ollama = Client(host: Live.host ?? Client.defaultHost)

    // MARK: Generate

    @Test
    func testGenerate() async throws {
        let response = try await ollama.generate(
            model: Live.chatModel, prompt: "Write a haiku about llamas.", options: Live.options,
            think: false)

        #expect(response.model == Live.chatModel)
        #expect(!response.response.isEmpty)
        #expect(response.thinking == nil)
        #expect(response.done)
        #expect(response.doneReason == .stop)
        #expect(abs(response.createdAt.timeIntervalSinceNow) < 60)

        let total = try #require(response.totalDuration)
        #expect(total > .zero && total < .seconds(300))
        #expect(try #require(response.evalDuration) < total)
        #expect(response.promptEvalCount ?? 0 > 0)
        #expect(response.evalCount ?? 0 > 0)
    }

    @Test
    func testGenerateStream() async throws {
        var request = Client.GenerateRequest(
            model: Live.chatModel, prompt: "Write a haiku about llamas.")
        request.options = Live.options
        request.think = false
        request.logprobs = true
        request.topLogprobs = 2

        var responses: [Client.GenerateResponse] = []
        for try await response in ollama.generateStream(request) {
            responses.append(response)
        }

        #expect(responses.count > 2)
        #expect(!responses.map(\.response).joined().isEmpty)
        #expect(responses.last?.done == true)
        #expect(responses.dropLast().allSatisfy { !$0.done && $0.doneReason == nil })

        let logprobs = responses.flatMap { $0.logprobs ?? [] }
        #expect(!logprobs.isEmpty)
        #expect(logprobs.allSatisfy { $0.logprob <= 0 && $0.topLogprobs?.count == 2 })
    }

    @Test
    func testGenerateWithSuffix() async throws {
        var request = Client.GenerateRequest(
            model: Live.insertModel, prompt: "def add(a, b):\n    ")
        request.suffix = "\n\nprint(add(1, 2))"
        request.options = Live.options

        let response = try await ollama.generate(request)
        #expect(response.response.contains("return"))
    }

    @Test
    func testGenerateWithImage() async throws {
        // A red square of 64x64 pixels.
        let image = try #require(Data(base64Encoded: Self.redSquare))
        let response = try await ollama.generate(
            model: Live.chatModel,
            prompt: "What is the color of this image? Answer with one word.",
            images: [image], options: Live.options, think: false)

        #expect(response.response.lowercased().contains("red"))
    }

    @Test
    func testGenerateStopsAtLength() async throws {
        let response = try await ollama.generate(
            model: Live.chatModel, prompt: "Count to one hundred.",
            options: ["num_predict": 4], think: false)

        #expect(response.doneReason == .length)
        #expect(response.evalCount == 4)
    }

    @Test
    func testLoadAndUnload() async throws {
        let load = try await ollama.generate(
            model: Live.chatModel, prompt: "", keepAlive: .minutes(10))
        #expect(load.doneReason == .load)

        let running = try #require(
            try await ollama.listRunningModels().models.first { $0.model == Live.chatModel })
        #expect(running.size > 0)
        #expect(running.contextLength ?? 0 > 0)
        let seconds = running.expiresAt.timeIntervalSinceNow
        #expect(seconds > 500 && seconds < 610)

        let forever = try await ollama.chat(
            model: Live.chatModel, messages: [], keepAlive: .forever)
        #expect(forever.doneReason == .load)
        let expiresAt = try await ollama.listRunningModels().models
            .first { $0.model == Live.chatModel }?.expiresAt
        #expect(try #require(expiresAt) > Date(timeIntervalSinceNow: 200 * 365 * 86_400))

        let unload = try await ollama.generate(model: Live.chatModel, prompt: "", keepAlive: .none)
        #expect(unload.doneReason == .unload)
    }

    @Test
    func testGenerateWithFormat() async throws {
        let schema: Value = [
            "type": "object",
            "properties": [
                "name": ["type": "string"],
                "hex": ["type": "string"],
                "count": ["type": "integer"],
            ],
            "required": ["name", "hex", "count"],
        ]
        let response = try await ollama.generate(
            model: Live.chatModel, prompt: "Give the name and the hex code of a color, and a number.",
            format: schema, options: Live.options, think: false)

        let object = try JSONDecoder().decode(
            Value.Object.self, from: Data(response.response.utf8))
        #expect(object["name"]?.stringValue != nil)
        #expect(object["hex"]?.stringValue != nil)
        #expect(object["count"]?.intValue != nil)
        // The model writes the properties in the order of the schema.
        let positions = ["\"name\"", "\"hex\"", "\"count\""].compactMap {
            response.response.range(of: $0)?.lowerBound
        }
        #expect(positions.count == 3 && positions == positions.sorted())
    }

    // MARK: Chat

    @Test
    func testChat() async throws {
        let response = try await ollama.chat(
            model: Live.chatModel,
            messages: [
                .system("You are a helpful AI assistant."),
                .user("What is the capital of France? Answer with one word."),
            ],
            options: Live.options, think: false)

        #expect(response.message.role == .assistant)
        #expect(response.message.content.contains("Paris"))
        #expect(response.message.thinking == nil)
        #expect(response.doneReason == .stop)
    }

    @Test
    func testChatStreamWithThinking() async throws {
        var text = ""
        var thinking = ""
        for try await response in ollama.chatStream(
            model: Live.chatModel, messages: [.user("What is 2 + 2?")],
            options: ["temperature": 0, "seed": 1, "num_predict": 64], think: true)
        {
            text += response.message.content
            thinking += response.message.thinking ?? ""
        }

        #expect(!thinking.isEmpty)
        #expect(!text.contains("<think>"))
    }

    @Test
    func testChatWithTool() async throws {
        var messages: [Chat.Message] = [
            .user("Use the tool to convert the color with red 1.0, green 1.0, and blue 0.0 to hex.")
        ]
        let response = try await ollama.chat(
            model: Live.chatModel, messages: messages, options: Live.options,
            tools: [hexColorTool], think: false)

        let call = try #require(response.message.toolCalls?.first)
        #expect(call.function.name == "rgb_to_hex")
        #expect(call.function.index == 0)
        #expect(call.id != nil)

        let input = try HexColorInput(
            red: #require(Double(call.function.arguments["red"] ?? .null, strict: false)),
            green: #require(Double(call.function.arguments["green"] ?? .null, strict: false)),
            blue: #require(Double(call.function.arguments["blue"] ?? .null, strict: false)))
        let result = try await hexColorTool(input)

        messages.append(response.message)
        messages.append(.tool(result, toolName: call.function.name, toolCallID: call.id))
        let answer = try await ollama.chat(
            model: Live.chatModel, messages: messages, options: Live.options,
            tools: [hexColorTool], think: false)
        #expect(answer.message.content.lowercased().contains("ffff00"))
    }

    @Test
    func testCancelStream() async throws {
        let task = Task {
            var count = 0
            for try await _ in ollama.generateStream(
                model: Live.chatModel, prompt: "Write a very long story.",
                options: ["num_predict": 100_000], think: false)
            {
                count += 1
                if count == 3 { break }
            }
            return count
        }
        #expect(try await task.value == 3)

        let cancelled = Task {
            for try await _ in ollama.generateStream(
                model: Live.chatModel, prompt: "Write a very long story.",
                options: ["num_predict": 100_000], think: false)
            {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }

        // The server can answer again immediately.
        _ = try await ollama.generate(
            model: Live.chatModel, prompt: "Hi", options: ["num_predict": 1], think: false)
    }

    // MARK: Embeddings

    @Test
    func testEmbed() async throws {
        let one = try await ollama.embed(model: Live.embedModel, input: "Why is the sky blue?")
        #expect(one.embeddings.rawValue.count == 1)
        #expect(one.totalDuration ?? .zero > .zero)
        #expect(one.promptEvalCount ?? 0 > 0)

        var request = Client.EmbedRequest(
            model: Live.embedModel, inputs: ["Why is the sky blue?", "Why is the grass green?"])
        request.dimensions = 64
        request.keepAlive = .none
        let two = try await ollama.embed(request)
        #expect(two.embeddings.rawValue.map(\.count) == [64, 64])

        // Without input, the server only loads the model, and it reports no durations.
        let none = try await ollama.embed(model: Live.embedModel, input: "")
        #expect(none.embeddings.rawValue.isEmpty)
        #expect(none.totalDuration == nil)
    }

    // MARK: System One

    @Test
    func testSystemOne() async throws {
        let response = try await ollama.systemOne(
            model: Live.decisionModel,
            state: "Our checkout has returned 500 errors since 9am.",
            questions: [
                "label": .choice(
                    instructions: "Which label fits this ticket?",
                    criteria: [
                        "billing": "Payments and refunds",
                        "bug": "Software errors",
                        "account": "Login and account access",
                    ]
                ),
                "refund": .noul(instructions: "Is the customer requesting a refund?"),
                "urgency": .score(
                    instructions: "How urgently does this ticket need a response?",
                    criteria: [
                        "Routine: no time pressure",
                        "Soon: a customer is inconvenienced",
                        "Immediate: a critical service is unavailable",
                    ]
                ),
            ]
        )

        #expect(response.usage.inputTokens > 0)

        let label = try #require(response.answers["label"]?.choice)
        #expect(label.option == "bug")
        #expect(Set(label.probabilities.keys) == ["billing", "bug", "account"])

        let refund = try #require(response.answers["refund"]?.noul)
        #expect((0...1).contains(refund.probability))

        let urgency = try #require(response.answers["urgency"]?.score)
        #expect((0...2).contains(urgency.value))
        #expect(urgency.legend.count == 3)
    }

    // MARK: Models

    @Test
    func testListAndShowModels() async throws {
        let models = try await ollama.listModels().models
        #expect(!models.isEmpty)

        let model = try #require(models.first { $0.model == Live.chatModel })
        #expect(model.capabilities?.isSuperset(of: [.completion, .vision, .tools, .thinking]) == true)
        #expect(model.modifiedAt < Date())

        // The server gives these values for a model in the GGUF format.
        let insertModel = try #require(models.first { $0.model == Live.insertModel })
        #expect(insertModel.details.contextLength ?? 0 > 0)
        #expect(insertModel.details.embeddingLength ?? 0 > 0)

        for model in models {
            let information = try await ollama.showModel(model.model)
            #expect(!information.modelfile.isEmpty)
            #expect(!information.info.isEmpty)
            #expect(information.capabilities == model.capabilities)
            #expect(information.modifiedAt != nil)
            #expect(information.tensors == nil)
        }

        var request = Client.ShowModelRequest(model: Live.embedModel)
        request.verbose = true
        #expect(try await ollama.showModel(request).tensors?.isEmpty == false)
    }

    /// Deletes a model after the function that creates and tests it, also if the function throws an error.
    private func deleting(_ name: Model.ID, after body: () async throws -> Void) async throws {
        let result: Result<Void, any Error>
        do {
            result = .success(try await body())
        } catch {
            result = .failure(error)
        }
        // The time limit cancels the task of a test, and a cancelled task sends no request.
        let deletion = await Task { try await ollama.deleteModel(name) }.result
        try result.get()
        try deletion.get()
    }

    @Test
    func testCreateCopyAndDeleteModel() async throws {
        let name: Model.ID = "test-\(UUID().uuidString.lowercased())"
        var request = Client.CreateModelRequest(name: name)
        request.from = Live.embedModel.rawValue
        request.system = "You are Mario."
        request.parameters = ["temperature": 0.7]
        request.licenses = ["First license", "Second license"]
        request.messages = [.user("Who are you?"), .assistant("It's-a me, Mario!")]

        try await deleting(name) {
            var progress: [Client.ProgressResponse] = []
            for try await update in ollama.createModelStream(request) {
                progress.append(update)
            }
            #expect(progress.last?.status == "success")

            let model = try await ollama.showModel(name)
            #expect(model.system == "You are Mario.")
            #expect(model.parameters?.contains("temperature") == true)
            #expect(model.licenses?.suffix(2) == ["First license", "Second license"])
            #expect(model.messages == request.messages)

            let copy: Model.ID = "\(name)-copy"
            try await deleting(copy) {
                let result = try await ollama.copyModel(source: name.rawValue, destination: copy.rawValue)
                #expect(result.status == "success")
            }
        }

        let error = await #expect(throws: Client.Error.self) {
            try await ollama.showModel(name)
        }
        #expect(error?.statusCode == 404)
        #expect(error?.message.contains("not found") == true)
    }

    @Test
    func testCreateModelFromFile() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).gguf")
        try Self.makeModelFile(architecture: "test").write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let digest = try await ollama.uploadBlob(contentsOf: file)
        #expect(try await ollama.blobExists(digest))

        let name: Model.ID = "test-\(UUID().uuidString.lowercased())"
        var request = Client.CreateModelRequest(name: name)
        request.files = ["model.gguf": digest]
        try await deleting(name) {
            try await ollama.createModel(request)
            let model = try await ollama.showModel(name)
            #expect(model.details.format == "gguf")
            #expect(model.details.family == "test")
        }

        // Data that the server does not have.
        let data = Data(UUID().uuidString.utf8)
        let other = try await ollama.uploadBlob(data)
        #expect(try await ollama.blobExists(other))
    }

    /// Creates a file in the GGUF format that has metadata but no tensors.
    private static func makeModelFile(architecture: String) -> Data {
        func bytes(_ value: some FixedWidthInteger) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        func string(_ text: String) -> Data {
            bytes(UInt64(text.utf8.count)) + Data(text.utf8)
        }
        let version: UInt32 = 3
        let numberOfTensors: UInt64 = 0
        let numberOfKeys: UInt64 = 1
        let stringType: UInt32 = 8
        return Data("GGUF".utf8) + bytes(version) + bytes(numberOfTensors) + bytes(numberOfKeys)
            + string("general.architecture") + bytes(stringType) + string(architecture)
    }

    @Test
    func testPullModel() async throws {
        // The server has the model, so it downloads nothing.
        var last: Client.ProgressResponse?
        for try await progress in ollama.pullModelStream(Live.embedModel) {
            last = progress
        }
        #expect(last?.status == "success")

        let error = await #expect(throws: Client.Error.self) {
            try await ollama.pullModel("test-\(UUID().uuidString.lowercased())")
        }
        #expect(error?.message.isEmpty == false)
    }

    @Test
    func testVersion() async throws {
        #expect(try await ollama.version().version.contains("."))
    }

    @Test
    func testErrors() async throws {
        let missing = await #expect(throws: Client.Error.self) {
            for try await _ in ollama.chatStream(model: "missing", messages: [.user("Hi")]) {}
        }
        #expect(missing?.code == .serverError)
        #expect(missing?.statusCode == 404)

        let invalid = await #expect(throws: Client.Error.self) {
            var request = Client.GenerateRequest(model: Live.embedModel, prompt: "Hi")
            request.logprobs = true
            request.topLogprobs = 21
            _ = try await ollama.generate(request)
        }
        #expect(invalid?.statusCode == 400)
        #expect(invalid?.message == "top_logprobs must be between 0 and 20")
    }

    private static let redSquare =
        "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAS0lEQVR42u3PQQkAAAgAsetfWiP4FgYrsKZeS0BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEDgsqnc8OJg6Ln3AAAAAElFTkSuQmCC"
}
