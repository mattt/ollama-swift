import Foundation
import Testing

@testable import Ollama

@Suite
struct ModelIDInvalidTests {
    private static let invalid = [
        "", ":", "namespace/:", "/", ":tag", "/model", "namespace/", "host//model",
        "/namespace/model",
    ]

    @Test(arguments: invalid)
    func missingPartFailsInitialization(rawValue: String) {
        #expect(Model.ID(rawValue: rawValue) == nil)
    }

    @Test(arguments: invalid)
    func missingPartFailsDecoding(rawValue: String) throws {
        let data = try JSONEncoder().encode(rawValue)
        do {
            _ = try JSONDecoder().decode(Model.ID.self, from: data)
            Issue.record("Expected invalid model ID to fail decoding")
        } catch DecodingError.dataCorrupted(let context) {
            #expect(context.debugDescription == "Invalid Identifier string: \(rawValue)")
        }
    }

    @Test(arguments: [
        "llama3:8b", "mistral", "namespace/model:tag", "gpt-oss:20b:cloud", "hf.co/user/model:tag",
        "https://registry.example.com:5000/namespace/model:tag",
    ])
    func acceptedModelIDsKeepTheirRepresentation(rawValue: String) throws {
        let identifier = try #require(Model.ID(rawValue: rawValue))
        #expect(identifier.rawValue == rawValue)
        let encoded = try JSONEncoder().encode(identifier)
        #expect(try JSONDecoder().decode(String.self, from: encoded) == rawValue)
        #expect(try JSONDecoder().decode(Model.ID.self, from: encoded).rawValue == rawValue)
    }

    @Test("An empty tag is the same as no tag", arguments: ["llama3.2", "namespace/llama3.2"])
    func emptyTag(name: String) throws {
        let identifier: Model.ID = "\(name):\("")"

        #expect(identifier.tag == nil)
        #expect(identifier.rawValue == name)
        #expect(identifier == Model.ID(rawValue: name))
    }
}
