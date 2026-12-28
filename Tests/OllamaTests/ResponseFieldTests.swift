import Foundation
import Testing

@testable import Ollama

/// Fields of the types in Ollama v0.40.26, `api/types.go`.
@Suite
struct ResponseFieldTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    /// Encodes the value and decodes it again, which finds a field that only one of them has.
    private func recode<T: Codable>(_ value: T) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
    }

    @Test
    func generateResponse() throws {
        // api/types.go:1148-1187. The values are from docs/api.md:147-160.
        let response = try decode(
            Client.GenerateResponse.self,
            """
            {
              "model": "llama3.2", "remote_model": "gpt-oss:120b", "remote_host": "https://ollama.com:443",
              "created_at": "2023-08-04T19:22:45.499127Z", "response": "", "thinking": "Hmm",
              "done": true, "done_reason": "stop", "context": [1, 2, 3],
              "total_duration": 5043500667, "load_duration": 5025959,
              "prompt_eval_count": 26, "prompt_eval_cached_count": 0, "prompt_eval_duration": 325953000,
              "eval_count": 290, "eval_duration": 4709213000,
              "tool_calls": [{"function": {"index": 0, "name": "f", "arguments": {"id": 9007199254740993}}}],
              "logprobs": [{
                "token": "Hel", "logprob": -0.25, "bytes": [72, 101, 108],
                "top_logprobs": [{"token": "Hel", "logprob": -0.25, "bytes": [72, 101, 108]}, {"token": "", "logprob": -9999}]
              }]
            }
            """)

        #expect(response.remoteModel == "gpt-oss:120b")
        #expect(response.remoteHost == "https://ollama.com:443")
        #expect(response.doneReason == .stop)
        #expect(response.thinking == "Hmm")
        #expect(response.context == [1, 2, 3])
        #expect(response.totalDuration == .nanoseconds(5_043_500_667))
        #expect(response.promptEvalCachedCount == 0)
        #expect(response.toolCalls?.first?.function.arguments["id"] == 9_007_199_254_740_993)

        let logprob = try #require(response.logprobs?.first)
        #expect(logprob.token == "Hel")
        #expect(logprob.logprob == -0.25)
        #expect(logprob.bytes == Array("Hel".utf8))
        #expect(logprob.topLogprobs?.map(\.token) == ["Hel", ""])
        #expect(logprob.topLogprobs?.last?.bytes == nil)
        #expect(try recode(response) == response)
    }

    @Test
    func chatResponse() throws {
        // api/types.go:665-694. The values are from docs/capabilities/tool-calling.mdx:225-250.
        let response = try decode(
            Client.ChatResponse.self,
            """
            {
              "model": "qwen3", "remote_model": "qwen3:235b", "remote_host": "https://ollama.com:443",
              "created_at": "2025-07-07T20:32:53.844124Z",
              "message": {
                "role": "assistant", "content": "", "thinking": "Hmm",
                "tool_calls": [
                  {"id": "call_1", "function": {"index": 0, "name": "get_temperature", "arguments": {"city": "New York"}}},
                  {"id": "call_2", "function": {"index": 1, "name": "get_conditions", "arguments": {"city": "New York"}}}
                ]
              },
              "done": true, "done_reason": "other",
              "logprobs": [{"token": "a", "logprob": 0}]
            }
            """)

        #expect(response.remoteModel == "qwen3:235b")
        #expect(response.remoteHost == "https://ollama.com:443")
        // An invented reason. The type accepts reasons that have no constant.
        #expect(response.doneReason == Client.DoneReason(rawValue: "other"))
        #expect(response.message.toolCalls?.map(\.function.index) == [0, 1])
        #expect(response.message.toolCalls?.map(\.id) == ["call_1", "call_2"])
        #expect(response.logprobs == [Client.Logprob(token: "a", logprob: 0)])
        #expect(response.totalDuration == nil)
        #expect(try recode(response) == response)
    }

    @Test
    func listResponse() throws {
        // api/types.go:1078-1088 and :1189-1203
        let response = try decode(
            Client.ListModelsResponse.self,
            """
            {"models": [{
              "name": "gpt-oss:120b-cloud", "model": "gpt-oss:120b-cloud",
              "remote_model": "gpt-oss:120b", "remote_host": "https://ollama.com:443",
              "modified_at": "2025-05-10T08:06:48.639712648-07:00", "size": 384, "digest": "0a8c",
              "details": {
                "parent_model": "", "format": "", "family": "gptoss", "families": null,
                "parameter_size": "116.8B", "quantization_level": "MXFP4",
                "context_length": 131072, "embedding_length": 2880
              },
              "capabilities": ["completion", "tools", "thinking", "decision", "speech", "image", "audio", "new"]
            }]}
            """)

        let model = try #require(response.models.first)
        #expect(model.remoteModel == "gpt-oss:120b")
        #expect(model.remoteHost == "https://ollama.com:443")
        #expect(model.details.contextLength == 131_072)
        #expect(model.details.embeddingLength == 2880)
        #expect(
            model.capabilities == [
                .completion, .tools, .thinking, .decision, .speech, .image, .audio, "new",
            ])
        #expect(try recode(response) == response)
    }

    @Test("The documented response, which has no Modelfile and no template")
    func documentedShowResponse() throws {
        // docs/openapi.yaml:3935-3995, with a part of model_info
        let response = try decode(
            Client.ShowModelResponse.self,
            """
            {
              "parameters": "temperature 0.7\\nnum_ctx 2048",
              "license": "Gemma Terms of Use", "licenses": ["Gemma Terms of Use"],
              "capabilities": ["completion", "thinking", "vision"],
              "thinking": {"values": [false, true], "default": true},
              "modified_at": "2025-08-14T15:49:43.634137516-07:00",
              "details": {
                "parent_model": "", "format": "gguf", "family": "gemma4", "families": ["gemma4"],
                "parameter_size": "8.0B", "quantization_level": "Q4_K_M"
              },
              "model_info": {"gemma4.context_length": 131072, "general.architecture": "gemma4"}
            }
            """)

        #expect(response.modelfile == "")
        #expect(response.template == "")
        #expect(response.licenses == ["Gemma Terms of Use"])
        #expect(response.thinking == Model.Thinking(values: [false, true], default: true))
        #expect(response.modifiedAt == Date(rfc3339: "2025-08-14T22:49:43.634137516Z"))
        #expect(response.info["gemma4.context_length"] == 131_072)
        #expect(try recode(response) == response)
    }

    @Test
    func showResponse() throws {
        // api/types.go:945-974
        let details =
            #"{"parent_model":"","format":"gguf","family":"llama","families":null,"parameter_size":"8B","quantization_level":"Q4_0"}"#
        let response = try decode(
            Client.ShowModelResponse.self,
            """
            {
              "modelfile": "FROM llama3.2", "template": "{{ .Prompt }}", "system": "Be brief.",
              "renderer": "qwen4", "parser": "qwen4", "template_source": "renderer_parser",
              "details": \(details),
              "messages": [{"role": "user", "content": "Hi"}],
              "remote_model": "a", "remote_host": "b",
              "model_info": {"general.architecture": "llama"},
              "projector_info": {"clip.has_vision_encoder": true},
              "tensors": [{"name": "token_embd.weight", "type": "F16", "shape": [4096, 9223372036854775808]}],
              "capabilities": ["completion"], "voices": ["alloy"],
              "requires": "0.40.0", "serving_context_length": 8192
            }
            """)

        #expect(response.system == "Be brief.")
        #expect(response.renderer == "qwen4")
        #expect(response.parser == "qwen4")
        #expect(response.templateSource == "renderer_parser")
        #expect(response.messages == [.user("Hi")])
        #expect(response.remoteModel == "a")
        #expect(response.remoteHost == "b")
        #expect(response.projectorInfo == ["clip.has_vision_encoder": true])
        #expect(
            response.tensors == [.init(name: "token_embd.weight", type: "F16", shape: [4096, 1 << 63])])
        #expect(response.voices == ["alloy"])
        #expect(response.requires == "0.40.0")
        #expect(response.servingContextLength == 8192)
        #expect(response.licenses == nil)
        #expect(try recode(response) == response)

        // The server omits an empty list of capabilities, and `model_info` can be null.
        let minimal = try decode(
            Client.ShowModelResponse.self,
            #"{"license":"MIT","details":\#(details),"model_info":null}"#)
        #expect(minimal.capabilities.isEmpty)
        #expect(minimal.info.isEmpty)
        #expect(minimal.licenses == ["MIT"])
    }

    @Test
    func systemOneResponse() throws {
        // api/types.go:770-784
        let response = try decode(
            Client.SystemOneResponse.self,
            #"{"model":"nimble","answers":{},"usage":{"input_tokens":120,"output_tokens":4},"prompt_eval_cached_count":100}"#
        )

        #expect(response.promptEvalCachedCount == 100)
        #expect(try recode(response) == response)
    }
}
