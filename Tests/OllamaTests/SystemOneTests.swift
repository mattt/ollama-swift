import Foundation
import Testing

@testable import Ollama

@Suite(.timeLimit(.minutes(1)))
struct SystemOneTests {
    private func encode<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    @Test
    func choiceQuestionEncoding() throws {
        let question = SystemOne.Question.choice(
            instructions: "Which label fits this ticket?",
            criteria: [
                "billing": "Payments and refunds",
                "bug": "Software errors",
                "account": nil,
            ]
        )

        #expect(
            try encode(question)
                == #"{"criteria":{"account":null,"billing":"Payments and refunds","bug":"Software errors"},"instructions":"Which label fits this ticket?","type":"choice"}"#
        )
    }

    @Test
    func noulQuestionEncoding() throws {
        let question = SystemOne.Question.noul(
            instructions: "Is the customer requesting a refund?"
        )

        #expect(
            try encode(question)
                == #"{"instructions":"Is the customer requesting a refund?","type":"noul"}"#
        )
    }

    @Test
    func noulQuestionWithCriteriaEncoding() throws {
        let question = SystemOne.Question.noul(
            instructions: "Is the customer requesting a refund?",
            criteria: .init(
                whenTrue: "The customer requests a refund",
                whenFalse: "No refund is requested"
            )
        )

        #expect(
            try encode(question)
                == #"{"criteria":{"false":"No refund is requested","true":"The customer requests a refund"},"instructions":"Is the customer requesting a refund?","type":"noul"}"#
        )
    }

    @Test
    func scoreQuestionEncoding() throws {
        let question = SystemOne.Question.score(
            instructions: "How urgently does this ticket need a response?",
            criteria: [
                "Routine: no time pressure",
                "Soon: a customer is inconvenienced",
                "Immediate: a critical service is unavailable",
            ]
        )

        #expect(
            try encode(question)
                == #"{"criteria":["Routine: no time pressure","Soon: a customer is inconvenienced","Immediate: a critical service is unavailable"],"instructions":"How urgently does this ticket need a response?","type":"score"}"#
        )
    }

    @Test
    func contentEncoding() throws {
        #expect(try encode(SystemOne.Content.string("State")) == #""State""#)
        #expect(
            try encode(SystemOne.Content.object(["ticket": "I was charged twice."]))
                == #"{"ticket":"I was charged twice."}"#
        )
        #expect(try encode(SystemOne.Content.array(["a", "b"])) == #"["a","b"]"#)

        let literal: SystemOne.Content = "State"
        #expect(try encode(literal) == #""State""#)
    }

    @Test
    func questionsRoundTrip() throws {
        let questions: [String: SystemOne.Question] = [
            "label": .choice(
                instructions: "Which label fits this ticket?",
                criteria: ["billing": "Payments and refunds", "bug": nil]
            ),
            "refund": .noul(instructions: "Is the customer requesting a refund?"),
            "urgency": .score(
                instructions: "How urgent is this?",
                criteria: ["Routine", "Soon", "Immediate"]
            ),
        ]

        let data = try JSONEncoder().encode(questions)
        let decoded = try JSONDecoder().decode([String: SystemOne.Question].self, from: data)

        #expect(decoded == questions)
    }

    @Test("`JSONEncoder` and `JSONDecoder` do not keep the order of the criteria")
    func roundTripSortsCriteria() throws {
        let question = SystemOne.Question.choice(instructions: "i", criteria: ["z": "Z", "a": "A"])
        let decoded = try JSONDecoder().decode(
            SystemOne.Question.self, from: JSONEncoder().encode(question))

        #expect(question.choiceCriteria?.keys == ["z", "a"])
        #expect(decoded.choiceCriteria?.keys == ["a", "z"])
        #expect(decoded != question)
        #expect(decoded.choiceCriteria?.dictionary == question.choiceCriteria?.dictionary)
    }

    @Test
    func requestValueEncoding() throws {
        // The client builds its request body through `Value`,
        // so the round trip through `Value` must preserve the wire format.
        let questions: [String: SystemOne.Question] = [
            "label": .choice(
                instructions: "Which label fits this ticket?",
                criteria: ["billing": "Payments and refunds", "bug": nil]
            ),
            "refund": .noul(instructions: "Is the customer requesting a refund?"),
        ]

        #expect(
            try encode(Value(questions))
                == #"{"label":{"criteria":{"billing":"Payments and refunds","bug":null},"instructions":"Which label fits this ticket?","type":"choice"},"refund":{"instructions":"Is the customer requesting a refund?","type":"noul"}}"#
        )

        let state: SystemOne.Content = ["ticket": "I was charged twice."]
        #expect(try encode(Value(state)) == #"{"ticket":"I was charged twice."}"#)
    }

    @Test
    func choiceResponseDecoding() throws {
        let json = #"""
            {
              "model": "nimble",
              "answers": {
                "label": {
                  "type": "choice",
                  "choice": "bug",
                  "probabilities": {"billing": 0.0125, "bug": 0.9781, "account": 0.0093},
                  "confidence": 0.8906
                }
              },
              "usage": {"input_tokens": 174, "output_tokens": 1}
            }
            """#

        let response = try JSONDecoder().decode(
            Client.SystemOneResponse.self, from: Data(json.utf8))

        #expect(response.model == "nimble")
        #expect(response.usage.inputTokens == 174)
        #expect(response.usage.outputTokens == 1)
        #expect(
            response.answers["label"]
                == .choice(
                    choice: "bug",
                    // A decoder of an app does not give the order of the keys.
                    probabilities: ["account": 0.0093, "billing": 0.0125, "bug": 0.9781],
                    confidence: 0.8906
                )
        )
    }

    @Test
    func noulAndScoreResponseDecoding() throws {
        let json = #"""
            {
              "model": "nimble",
              "answers": {
                "refund": {"type": "noul", "noul": 0.9989},
                "urgency": {
                  "type": "score",
                  "score": 0.8308,
                  "legend": {"0": "Routine", "1": "Soon", "2": "Immediate"},
                  "probabilities": {"0": 0.25, "1": 0.6692, "2": 0.0808},
                  "confidence": 0.1234
                }
              },
              "usage": {"input_tokens": 200, "output_tokens": 2}
            }
            """#

        let response = try JSONDecoder().decode(
            Client.SystemOneResponse.self, from: Data(json.utf8))

        #expect(response.answers["refund"] == .noul(probability: 0.9989))
        #expect(
            response.answers["urgency"]
                == .score(
                    score: 0.8308,
                    legend: ["0": "Routine", "1": "Soon", "2": "Immediate"],
                    probabilities: ["0": 0.25, "1": 0.6692, "2": 0.0808],
                    confidence: 0.1234
                )
        )
    }

    @Test
    func answerProperties() {
        let choice = SystemOne.Answer.choice(
            choice: "bug", probabilities: ["bug": 0.75, "billing": 0.25], confidence: 0.5)
        #expect(choice.type == "choice")
        #expect(choice.choice?.option == "bug")
        #expect(choice.choice?.probabilities == ["bug": 0.75, "billing": 0.25])
        #expect(choice.choice?.confidence == 0.5)
        #expect(choice.noul == nil)
        #expect(choice.score == nil)

        let noul = SystemOne.Answer.noul(probability: 0.75)
        #expect(noul.type == "noul")
        #expect(noul.noul?.probability == 0.75)
        #expect(noul.choice == nil)

        let score = SystemOne.Answer.score(
            score: 1.5, legend: ["0": "Low"], probabilities: ["0": 1], confidence: 0.25)
        #expect(score.type == "score")
        #expect(score.score?.value == 1.5)
        #expect(score.score?.legend == ["0": "Low"])
        #expect(score.score?.probabilities == ["0": 1])
        #expect(score.score?.confidence == 0.25)
        #expect(score.noul == nil)
    }

    /// Ollama keeps the answers in the order of the request (api/types.go:777),
    /// and the probabilities in the order of the criteria (decision/types.go:34).
    @Test
    func responseKeepsOrder() async throws {
        let keys = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
        let numbers = keys.indices.map { "\"\($0 + 1)\":0.1" }.joined(separator: ",")
        let texts = keys.indices.map { "\"\($0 + 1)\":\"Level\"" }.joined(separator: ",")
        let options = keys.map { "\"\($0)\":0.1" }.joined(separator: ",")
        let answers = keys.map { key in
            key == "w"
                ? #""w":{"type":"score","score":1,"legend":{\#(texts)},"probabilities":{\#(numbers)},"confidence":0}"#
                : #""\#(key)":{"type":"choice","choice":"q","probabilities":{\#(options)},"confidence":0}"#
        }
        let server = StubServer(
            .json(
                #"{"model":"nimble","answers":{\#(answers.joined(separator: ","))},"usage":{"input_tokens":1,"output_tokens":1}}"#
            ))
        let response = try await server.client().systemOne(
            model: "nimble", state: "State", questions: ["q": .noul(instructions: "Is it?")])

        #expect(response.answers.keys == keys)
        #expect(response.answers["q"]?.choice?.probabilities.keys == keys)
        #expect(response.answers["w"]?.score?.probabilities.keys == (1...10).map(String.init))
        #expect(response.answers["w"]?.score?.legend.keys == (1...10).map(String.init))
    }

    @Test
    func questionProperties() {
        let choice = SystemOne.Question.choice(
            instructions: "Which label?", criteria: ["bug": "Software errors", "account": nil])
        #expect(choice.type == "choice")
        #expect(choice.choiceCriteria?.keys == ["bug", "account"])
        #expect(choice.noulCriteria == nil)
        #expect(choice.scoreCriteria == nil)

        let noul = SystemOne.Question.noul(instructions: "Is it?", criteria: .init(whenTrue: "Yes"))
        #expect(noul.type == "noul")
        #expect(noul.noulCriteria == .init(whenTrue: "Yes"))
        #expect(noul.choiceCriteria == nil)
        #expect(SystemOne.Question.noul(instructions: "Is it?").noulCriteria == nil)

        let score = SystemOne.Question.score(instructions: "How much?", criteria: ["Low", "High"])
        #expect(score.type == "score")
        #expect(score.scoreCriteria == ["Low", "High"])
        #expect(score.choiceCriteria == nil)
    }

    @Test("An answer with a new type does not prevent the use of the other answers")
    func unknownAnswerType() throws {
        let json = #"""
            {
              "model": "nimble",
              "answers": {
                "new": {"type": "rank", "rank": ["b", "a"]},
                "refund": {"type": "noul", "noul": 0.9989}
              },
              "usage": {"input_tokens": 200, "output_tokens": 2}
            }
            """#

        let response = try JSONDecoder().decode(
            Client.SystemOneResponse.self, from: Data(json.utf8))
        let answer = try #require(response.answers["new"])

        #expect(answer.type == "rank")
        #expect(answer.choice == nil)
        #expect(answer.noul == nil)
        #expect(answer.score == nil)
        #expect(response.answers["refund"]?.noul?.probability == 0.9989)

        let decoded = try JSONDecoder().decode(
            Client.SystemOneResponse.self, from: JSONEncoder().encode(response))
        #expect(decoded == response)
    }
}
