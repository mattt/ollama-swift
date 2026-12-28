import Foundation
import Testing

@testable import Ollama

/// The names of the fields and constants, compared with JSON text.
///
/// A test that encodes a value and decodes it again does not find a wrong name.
@Suite
struct ResponseContentTests {
    private static let date = Date(timeIntervalSinceReferenceDate: 780_000_000)
    private static let details = Model.Details(
        format: "gguf", family: "llama", families: ["llama", "clip"], parameterSize: "8B",
        quantizationLevel: "Q4_K_M", parentModel: "parent")
    private static let detailsJSON =
        #"{"parent_model":"p","format":"gguf","family":"llama","families":["llama","clip"],"parameter_size":"8B","quantization_level":"Q4_0"}"#

    private func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    @Test
    func metrics() throws {
        let metrics =
            #""total_duration":1,"load_duration":2,"prompt_eval_count":3,"prompt_eval_cached_count":4,"prompt_eval_duration":5,"eval_count":6,"eval_duration":7"#
        let generate = try decode(
            Client.GenerateResponse.self,
            #"{"model":"m","created_at":"2023-08-04T19:22:45Z","response":"r","done":true,\#(metrics)}"#)
        #expect(generate.totalDuration == .nanoseconds(1))
        #expect(generate.loadDuration == .nanoseconds(2))
        #expect(generate.promptEvalCount == 3)
        #expect(generate.promptEvalCachedCount == 4)
        #expect(generate.promptEvalDuration == .nanoseconds(5))
        #expect(generate.evalCount == 6)
        #expect(generate.evalDuration == .nanoseconds(7))

        let chat = try decode(
            Client.ChatResponse.self,
            #"{"model":"m","created_at":"2023-08-04T19:22:45Z","message":{"role":"assistant","content":"r"},"done":true,\#(metrics)}"#)
        #expect(chat.totalDuration == .nanoseconds(1))
        #expect(chat.loadDuration == .nanoseconds(2))
        #expect(chat.promptEvalCount == 3)
        #expect(chat.promptEvalCachedCount == 4)
        #expect(chat.promptEvalDuration == .nanoseconds(5))
        #expect(chat.evalCount == 6)
        #expect(chat.evalDuration == .nanoseconds(7))
    }

    @Test
    func initializersStoreEachParameter() throws {
        let metrics =
            #""eval_count":6,"eval_duration":7,"load_duration":2,"#
        #expect(
            try json(
                Client.GenerateResponse(
                    model: "m", createdAt: Self.date, response: "r", done: true, context: [1], thinking: "t",
                    totalDuration: .nanoseconds(1), loadDuration: .nanoseconds(2), promptEvalCount: 3,
                    promptEvalDuration: .nanoseconds(5), evalCount: 6, evalDuration: .nanoseconds(7)))
                == #"{"context":[1],"created_at":"2025-09-19T18:40:00Z","done":true,\#(metrics)"model":"m","prompt_eval_count":3,"prompt_eval_duration":5,"response":"r","thinking":"t","total_duration":1}"#
        )
        #expect(
            try json(
                Client.ChatResponse(
                    model: "m", createdAt: Self.date, message: .assistant("r"), done: true,
                    totalDuration: .nanoseconds(1), loadDuration: .nanoseconds(2), promptEvalCount: 3,
                    promptEvalDuration: .nanoseconds(5), evalCount: 6, evalDuration: .nanoseconds(7)))
                == #"{"created_at":"2025-09-19T18:40:00Z","done":true,\#(metrics)"message":{"content":"r","role":"assistant"},"model":"m","prompt_eval_count":3,"prompt_eval_duration":5,"total_duration":1}"#
        )
        let detailsJSON =
            #"{"families":["llama","clip"],"family":"llama","format":"gguf","parameter_size":"8B","parent_model":"parent","quantization_level":"Q4_K_M"}"#
        #expect(try json(Self.details) == detailsJSON)
        #expect(
            try json(
                Client.ListModelsResponse.Model(
                    name: "n", model: "m", modifiedAt: Self.date, size: 1, digest: "d", details: Self.details))
                == #"{"details":\#(detailsJSON),"digest":"d","model":"m","modified_at":"2025-09-19T18:40:00Z","name":"n","size":1}"#
        )
        #expect(
            try json(
                Client.ListRunningModelsResponse.Model(
                    name: "n", model: "m", size: 1, digest: "d", details: Self.details,
                    expiresAt: Self.date, sizeVRAM: 2))
                == #"{"details":\#(detailsJSON),"digest":"d","expires_at":"2025-09-19T18:40:00Z","model":"m","name":"n","size":1,"size_vram":2}"#
        )
        var show = Client.ShowModelResponse(
            modelfile: "f", parameters: "p", template: "t", details: Self.details, info: ["a": 1],
            capabilities: [.vision])
        show.modifiedAt = Self.date
        #expect(
            try json(show)
                == #"{"capabilities":["vision"],"details":\#(detailsJSON),"model_info":{"a":1},"modelfile":"f","modified_at":"2025-09-19T18:40:00Z","parameters":"p","template":"t"}"#
        )
        #expect(
            try json(Client.SystemOneResponse.Usage(inputTokens: 1, outputTokens: 2))
                == #"{"input_tokens":1,"output_tokens":2}"#)
    }

    @Test
    func listsAndShow() throws {
        let tags = try decode(
            Client.ListModelsResponse.self,
            #"{"models":[{"name":"n","model":"m","modified_at":"2025-01-01T00:00:00Z","size":1,"digest":"d","details":\#(Self.detailsJSON)}]}"#)
        let model = try #require(tags.models.first)
        #expect(model.name == "n" && model.model == "m" && model.size == 1 && model.digest == "d")
        #expect(model.details.format == "gguf" && model.details.family == "llama")
        #expect(model.details.families == ["llama", "clip"])
        #expect(model.details.parentModel == "p")
        #expect(model.details.parameterSize == "8B" && model.details.quantizationLevel == "Q4_0")

        let ps = try decode(
            Client.ListRunningModelsResponse.self,
            #"{"models":[{"name":"n","model":"m","size":2,"digest":"d","details":\#(Self.detailsJSON),"expires_at":"2025-01-01T00:00:00Z","size_vram":1,"context_length":4096}]}"#)
        #expect(ps.models.first?.size == 2)
        #expect(ps.models.first?.sizeVRAM == 1)
        #expect(ps.models.first?.name == "n" && ps.models.first?.digest == "d")

        let show = try decode(
            Client.ShowModelResponse.self,
            #"{"modelfile":"f","parameters":"stop \"a\"","template":"t","license":"MIT\nApache","licenses":["MIT","Apache"],"details":\#(Self.detailsJSON),"model_info":{},"tensors":[{"name":"n","type":"F16","shape":[1,2]}]}"#)
        #expect(show.modelfile == "f")
        #expect(show.template == "t")
        #expect(show.parameters == #"stop "a""#)
        #expect(show.licenses == ["MIT", "Apache"])
    }

    @Test
    func nullDatesAndDurations() throws {
        let show = try decode(
            Client.ShowModelResponse.self, #"{"details":\#(Self.detailsJSON),"modified_at":null}"#)
        #expect(show.modifiedAt == nil)
        let embed = try decode(
            Client.EmbedResponse.self, #"{"model":"m","embeddings":[],"total_duration":null}"#)
        #expect(embed.totalDuration == nil)
    }

    @Test
    func logprobs() throws {
        let logprob = try decode(
            Client.Logprob.self,
            #"{"token":"a","logprob":-0.25,"bytes":[97],"top_logprobs":[{"token":"b","logprob":-0.5,"bytes":[98]}]}"#)
        var candidate = Client.Logprob.Candidate(token: "b", logprob: -0.5)
        candidate.bytes = [98]
        var expected = Client.Logprob(token: "a", logprob: -0.25)
        expected.bytes = [97]
        expected.topLogprobs = [candidate]
        #expect(logprob == expected)
    }

    @Test
    func progress() throws {
        let progress = try decode(
            Client.ProgressResponse.self, #"{"status":"success ","digest":"sha256:1","total":0,"completed":0}"#)
        #expect(progress.digest == "sha256:1")
        #expect(progress.fractionCompleted == nil)
    }

    @Test
    func webResponses() {
        #expect(Client.WebFetchResponse(title: "t", content: "c").title == "t")
        #expect(throws: DecodingError.self) { try decode(Client.WebSearchResponse.self, "{}") }
    }

    @Test
    func embeddingsKeepTheirOrder() throws {
        let embeddings: Embeddings = [[1, 2], [3, 4]]
        #expect(embeddings.rawValue == [[1, 2], [3, 4]])
        #expect(try decode([[Double]].self, json(embeddings)) == [[1, 2], [3, 4]])
    }

    @Test
    func answersEncodeEachField() throws {
        #expect(
            try json(SystemOne.Answer.choice(choice: "a", probabilities: ["a": 1], confidence: 0.5))
                == #"{"choice":"a","confidence":0.5,"probabilities":{"a":1},"type":"choice"}"#)
        #expect(try json(SystemOne.Answer.noul(probability: 0.5)) == #"{"noul":0.5,"type":"noul"}"#)
        #expect(
            try json(
                SystemOne.Answer.score(
                    score: 1.5, legend: ["0": "Low"], probabilities: ["0": 1], confidence: 0.25))
                == #"{"confidence":0.25,"legend":{"0":"Low"},"probabilities":{"0":1},"score":1.5,"type":"score"}"#)
        let text = #"{"rank":["b","a"],"type":"rank"}"#
        #expect(try json(decode(SystemOne.Answer.self, text)) == text)
    }

    @Test
    func questionsAndContent() throws {
        #expect(throws: DecodingError.self) {
            try decode(SystemOne.Question.self, #"{"type":"rank","instructions":"i"}"#)
        }
        let question = SystemOne.Question.noul(instructions: "i", criteria: .init(whenTrue: "t"))
        #expect(try json(question) == #"{"criteria":{"true":"t"},"instructions":"i","type":"noul"}"#)
        #expect(try decode(SystemOne.Question.self, json(question)) == question)
        #expect(
            try decode(
                SystemOne.Question.self,
                #"{"type":"noul","instructions":"i","criteria":{"true":"t","false":"f"}}"#)
                == .noul(instructions: "i", criteria: .init(whenTrue: "t", whenFalse: "f")))

        #expect(try decode(SystemOne.Content.self, #"["a",1]"#) == .array(["a", 1]))
        let name = "x"
        #expect(SystemOne.Content.string("a x") == "a \(name)")
        #expect(SystemOne.Content.array(["a", "b"]) == ["a", "b"])
    }

    @Test
    func messageFactories() {
        let image = Data([1])
        #expect(Chat.Message.system("a", images: [image]).value == ["role": "system", "content": "a", "images": ["AQ=="]])
        #expect(Chat.Message.user("a", images: [image]).value == ["role": "user", "content": "a", "images": ["AQ=="]])
        #expect(
            Chat.Message.assistant("a", images: [image], thinking: "t").value
                == ["role": "assistant", "content": "a", "images": ["AQ=="], "thinking": "t"])
        #expect(
            Chat.Message.assistant("", toolCalls: [.init(function: .init(name: "f", arguments: [:]))]).value
                == ["role": "assistant", "content": "", "tool_calls": [["function": ["name": "f", "arguments": [:]]]]])
    }

    @Test
    func constants() throws {
        #expect(
            [Client.DoneReason.stop, .length, .load, .unload].map(\.rawValue)
                == ["stop", "length", "load", "unload"])
        #expect(
            [Chat.Message.Role.system, .user, .assistant, .tool].map(\.rawValue)
                == ["system", "user", "assistant", "tool"])
        #expect(
            [
                Model.Capability.completion, .tools, .insert, .vision, .embedding, .thinking, .image, .audio,
                .decision, .speech,
            ].map(\.rawValue) == [
                "completion", "tools", "insert", "vision", "embedding", "thinking", "image", "audio",
                "decision", "speech",
            ])
        #expect([Think.low, .medium, .high, .max].map(\.level) == ["low", "medium", "high", "max"])
        #expect(try decode(Model.Capability.self, #""New""#).rawValue == "New")
    }
}
