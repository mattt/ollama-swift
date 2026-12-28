import Foundation
import Testing

@testable import Ollama

@Suite(.timeLimit(.minutes(1)))
struct ThinkTests {
    @Test
    func literals() {
        let think: Think = true
        #expect(think == Think(true))
        #expect(think.isEnabled == true)
        #expect(think.level == nil)

        let level: Think = "minimal"
        #expect(level == Think(level: "minimal"))
        #expect(level.isEnabled == nil)
        #expect(level.level == "minimal")
        #expect(Think.high == "high")
    }

    @Test(
        "Requests with think",
        arguments: [
            (nil, nil), (true, "true"), (false, "false"), (.max, #""max""#),
            ("minimal", #""minimal""#),
        ] as [(Think?, String?)])
    func request(think: Think?, json: String?) async throws {
        // docs/api.md:688-703 and :147-160, without the metrics.
        let server = StubServer { request in
            request.path == "/api/chat"
                ? .json(
                    #"{"model":"llama3.2","created_at":"2023-12-12T14:13:43.416799Z","message":{"role":"assistant","content":"Hello!"},"done":true}"#
                )
                : .json(
                    #"{"model":"llama3.2","created_at":"2023-08-04T19:22:45.499127Z","response":"","done":true}"#
                )
        }
        let client = server.client()
        _ = try await client.generate(model: "llama3.2", prompt: "Hi", think: think)
        _ = try await client.chat(model: "llama3.2", messages: [.user("Hi")], think: think)

        #expect(server.requests.count == 2)
        for request in server.requests {
            if let json {
                #expect(request.text.contains(#""think":\#(json)"#))
            } else {
                #expect(!request.text.contains("think"))
            }
        }
    }

    @Test
    func thinkingOfModel() throws {
        // docs/capabilities/thinking.mdx:24-29
        let levels = try JSONDecoder().decode(
            Model.Thinking.self,
            from: Data(#"{"values":["low","medium","high"],"default":"medium"}"#.utf8))
        #expect(levels == Model.Thinking(values: [.low, .medium, .high], default: .medium))

        // server/model_thinking.go:76-78
        let none = try JSONDecoder().decode(
            Model.Thinking.self, from: Data(#"{"values":[false],"default":false}"#.utf8))
        #expect(none == Model.Thinking(values: [false], default: false))

        for thinking in [levels, none] {
            let data = try JSONEncoder().encode(thinking)
            #expect(try JSONDecoder().decode(Model.Thinking.self, from: data) == thinking)
        }
    }

    @Test
    func descriptions() {
        #expect(Think(true).description == "true")
        #expect(Think.high.description == "high")
        #expect(("true" as Think).level == "true")
    }
}
