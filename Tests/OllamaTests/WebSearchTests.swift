import Foundation
import Testing

@testable import Ollama

@Suite(.timeLimit(.minutes(1)))
struct WebSearchTests {
    @Test
    func search() async throws {
        // docs/capabilities/web-search.mdx:55-63
        let server = StubServer(
            .json(
                #"{"results":[{"title":"Ollama","url":"https://ollama.com/","content":"Cloud models are now available..."}]}"#
            ))
        let client = server.client(headers: ["Authorization": "Bearer key"])
        let response = try await client.webSearch("what is ollama?")
        _ = try await client.webSearch("what is ollama?", maxResults: 1)

        #expect(
            response.results == [
                .init(
                    title: "Ollama", url: "https://ollama.com/",
                    content: "Cloud models are now available...")
            ])
        #expect(server.requests.map(\.path) == ["/api/web_search", "/api/web_search"])
        #expect(
            server.requests.map(\.text) == [
                #"{"query":"what is ollama?"}"#, #"{"query":"what is ollama?","max_results":1}"#,
            ])
        #expect(
            try JSONDecoder().decode(
                Client.WebSearchResponse.self, from: JSONEncoder().encode(response)) == response)
    }

    @Test
    func searchWithoutMatches() async throws {
        // docs/openapi.yaml:1720-1724
        let server = StubServer(.json(#"{"results":null}"#))

        #expect(try await server.client().webSearch("a").results.isEmpty)
    }

    @Test
    func fetch() async throws {
        // docs/openapi.yaml:4419-4427
        let server = StubServer(
            .json(
                #"{"title":"Ollama","content":"Ollama lets you run and build with open models.","links":["https://ollama.com/download"]}"#
            ))
        let response = try await server.client().webFetch("https://ollama.com/")

        #expect(response.title == "Ollama")
        #expect(response.content == "Ollama lets you run and build with open models.")
        #expect(response.links == ["https://ollama.com/download"])
        #expect(try server.request().path == "/api/web_fetch")
        #expect(try server.request().text == #"{"url":"https://ollama.com/"}"#)
    }

    @Test("Errors with text that is not JSON")
    func plainTextError() async throws {
        let server = StubServer(.json("unauthorized", status: 401))

        let error = await #expect(throws: Client.Error.self) {
            try await server.client().webSearch("a")
        }
        #expect(error?.statusCode == 401)
        #expect(error?.message == "unauthorized")
    }
}
