import Foundation
import Testing

@testable import Ollama

@Suite(.timeLimit(.minutes(1)))
struct ErrorTests {
    /// Returns the error from a request that gets the given response.
    private func error(_ response: StubServer.Response) async throws -> Client.Error {
        let server = StubServer(response)
        return try #require(
            await #expect(throws: Client.Error.self) {
                try await server.client().showModel("llama3.2")
            })
    }

    @Test
    func reportsMessageFromServer() async throws {
        // ollama v0.40.26, server/routes.go:1870
        let error = try await error(.json(#"{"error":"model 'llama3.2' not found"}"#, status: 404))

        #expect(error.code == .serverError)
        #expect(error.statusCode == 404)
        #expect(error.message == "model 'llama3.2' not found")
        #expect(error.signInURL == nil)
        #expect(error.description == "Server error (status 404): model 'llama3.2' not found")
        #expect(error.localizedDescription == "model 'llama3.2' not found")
    }

    @Test
    func reportsSignInURL() async throws {
        // ollama v0.40.26, server/cloud_proxy.go:407-424
        let error = try await error(
            .json(
                #"{"error":"unauthorized","signin_url":"https://ollama.com/connect?name=mac&key=abc"}"#,
                status: 401))

        #expect(error.statusCode == 401)
        #expect(error.signInURL == URL(string: "https://ollama.com/connect?name=mac&key=abc"))
    }

    @Test
    func reportsMessageFromErrorObject() async throws {
        // Endpoints under /v1 send the OpenAI form: openai/openai.go:31-40
        let error = try await error(
            .json(#"{"error":{"message":"model is required","type":"invalid_request_error"}}"#, status: 400))

        #expect(error.message == "model is required")
    }

    @Test
    func reportsPlainText() async throws {
        let error = try await error(.json("404 page not found\n", status: 404))
        #expect(error.message == "404 page not found")
    }

    @Test(
        "The server can report an error after it sent the status 200",
        arguments: [
            // A complete response can also contain an error.
            (#"{"status":"success","error":"failure"}"#, "failure"),
            (#"{"error":"failure","status":"success"}"#, "failure"),
            (#"{"status":"success","error":{"message":"failure","code":1}}"#, "failure"),
            // The key can have escape sequences.
            (#"{"status":"success","\u0065rror":"failure"}"#, "failure"),
            (#"{"status":"success","err\u006Fr":"failure"}"#, "failure"),
            (#"{"status":"success","error":{"code":1}}"#, #"{"status":"success","error":{"code":1}}"#),
            (#"{"status":"success","error":true}"#, #"{"status":"success","error":true}"#),
        ])
    func reportsErrorObjectWithStatus200(json: String, message: String) async throws {
        let client = StubServer(.lines([json])).client()
        let requests: [@Sendable () async throws -> Void] = [
            { try await client.copyModel(source: "a", destination: "b") },
            // The client does not decode the response of this request.
            { try await client.deleteModel("a") },
            { try await client.pullModel("a") },
        ]
        for (index, request) in requests.enumerated() {
            let error = await #expect(throws: Client.Error.self, "request \(index)") { try await request() }
            #expect(error?.code == .serverError)
            #expect(error?.statusCode == 200)
            #expect(error?.message == message)
        }
    }

    @Test(
        "Responses that are not errors",
        arguments: [
            #""error":null"#, #""error":"" "#, #""error":false"#, #""digest":"error""#, #""digest":"\u0065rror""#,
            #""digest":"{\"error\":\"failure\"}""#, #""details":{"error":"failure"}"#,
        ])
    func acceptsResponseWithoutError(member: String) async throws {
        let client = StubServer(.lines([#"{"status":"success",\#(member)}"#])).client()
        #expect(try await client.copyModel(source: "a", destination: "b").status == "success")
        try await client.deleteModel("a")
        try await client.pullModel("a")
    }

    @Test(arguments: [300, 304, 399])
    func rejectsOtherStatus(status: Int) async throws {
        let server = StubServer(.json(#"{"status":"success"}"#, status: status))
        let client = server.client()

        let error = await #expect(throws: Client.Error.self) {
            try await client.copyModel(source: "a", destination: "b")
        }
        #expect(error?.statusCode == status)
        let streamError = await #expect(throws: Client.Error.self) { try await client.pullModel("a") }
        #expect(streamError?.statusCode == status)
    }

    @Test
    func describesStatusOfEmptyBody() async throws {
        let error = try await error(.json("", status: 403))
        #expect(error.statusCode == 403)
        #expect(!error.message.isEmpty)
    }

    @Test
    func keepsHeadersOfResponse() async throws {
        let error = try await error(
            .json(#"{"error":"too many requests"}"#, status: 429, headers: ["Retry-After": "30"]))
        #expect(error.response?.value(forHTTPHeaderField: "Retry-After") == "30")
    }

    @Test
    func keepsDecodingError() async throws {
        let error = try await error(.json(#"{"unexpected":true}"#))
        #expect(error.code == .decodingFailed)
        #expect(error.statusCode == 200)
        #expect(error.underlyingError is DecodingError)
    }

    @Test
    func reportsEmptyResponse() async throws {
        let error = try await error(.json(""))
        #expect(error.code == .invalidResponse)
    }

    @Test
    func doesNotWrapTransportErrors() async throws {
        let server = StubServer(StubServer.Response(failure: URLError(.networkConnectionLost)))
        await #expect(throws: URLError.self) {
            try await server.client().version()
        }
    }

    /// One request for each way in which the client sends a request.
    private static let requests: [@Sendable (Client) async throws -> Void] = [
        { _ = try await $0.version() },
        { _ = try await $0.chat(model: "llama3.2", messages: [.user("Hi")]) },
        { for try await _ in $0.chatStream(model: "llama3.2", messages: [.user("Hi")]) {} },
        { try await $0.deleteModel("llama3.2") },
        { try await $0.pullModel("llama3.2") },
        { try await $0.pushModel("llama3.2") },
    ]

    @Test(arguments: requests.indices)
    func cancelledRequestThrowsCancellationError(index: Int) async throws {
        let server = StubServer(.init(staysOpen: true))
        let task = Task { try await Self.requests[index](server.client()) }
        while server.requests.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test("A task that is already cancelled sends no request", arguments: requests.indices)
    func cancelledTaskSendsNothing(index: Int) async throws {
        let server = StubServer(.json(#"{"status":"success","version":"0.40.26"}"#))
        let client = server.client()
        for _ in 0..<20 {
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                try await Self.requests[index](client)
            }
            await #expect(throws: CancellationError.self) { try await task.value }
        }
        // A request that the client starts too late arrives before this one.
        _ = try await client.version()
        try await Task.sleep(for: .milliseconds(20))
        #expect(server.requests.count == 1)
    }

    @Test("A stream from a cancelled task has no objects for another task")
    func streamOfCancelledTask() async throws {
        let server = StubServer(.lines([#"{"status":"success"}"#]))
        let client = server.client()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return client.pullModelStream("llama3.2")
        }
        let stream = await task.value
        await #expect(throws: CancellationError.self) { for try await _ in stream {} }
        #expect(server.requests.isEmpty)
    }

    @Test("An error of the session is not a cancellation of the task")
    func sessionCancellation() async throws {
        let server = StubServer(StubServer.Response(failure: URLError(.cancelled)))
        let error = await #expect(throws: URLError.self) { try await server.client().version() }
        #expect(error?.code == .cancelled)
    }

    /// Ollama sends this body if a remote server gives an error without a body
    /// (ollama v0.40.26, server/routes.go:468-471, api/client.go:285-287).
    @Test
    func describesStatusOfEmptyMessage() async throws {
        let error = try await error(
            .json(#"{"StatusCode":502,"Status":"502 Bad Gateway","error":""}"#, status: 502))
        #expect(error.statusCode == 502)
        #expect(error.message == HTTPURLResponse.localizedString(forStatusCode: 502))
    }

    @Test("A stream reports text that is not JSON, such as the error page of a proxy")
    func plainTextErrorOfStream() async throws {
        let server = StubServer(.json("<html>\nBad Gateway\n</html>\n", status: 502))
        let error = await #expect(throws: Client.Error.self) {
            for try await _ in server.client().generateStream(model: "m", prompt: "") {}
        }
        #expect(error?.code == .serverError)
        #expect(error?.statusCode == 502)
        #expect(error?.message == "<html>\nBad Gateway\n</html>")
    }

    @Test
    func errorsHaveTheirResponse() async throws {
        let server = StubServer(.json(""))
        let empty = await #expect(throws: Client.Error.self) { try await server.client().version() }
        #expect(empty?.statusCode == 200)
        let incomplete = await #expect(throws: Client.Error.self) {
            try await server.client().pullModel("m")
        }
        #expect(incomplete?.statusCode == 200)
        #expect(
            incomplete?.description
                == "Incomplete stream (status 200): The stream ended before the server finished the response.")
    }

    @Test
    func errorCodes() async throws {
        let codes: [Client.Error.Code] = [
            .invalidRequest, .serverError, .decodingFailed, .incompleteStream, .invalidResponse,
        ]
        #expect(Set(codes).count == codes.count)
        #expect(Client.Error(.invalidRequest, message: "No").description == "Invalid request: No")

        let text = await #expect(throws: Client.Error.self) {
            try await StubServer(.json("unauthorized", status: 401)).client().version()
        }
        #expect(text?.code == .serverError)

        // An empty string is not a URL. The message must still arrive.
        let signIn = await #expect(throws: Client.Error.self) {
            try await StubServer(.json(#"{"error":"unauthorized","signin_url":""}"#, status: 401))
                .client().version()
        }
        #expect(signIn?.message == "unauthorized")
        #expect(signIn?.signInURL == nil)
    }
}
