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

    @Test(
        "An error does not repeat a key of the client",
        arguments: [
            (401, #"{"error":"Invalid token: Bearer fake/key-1"}"#, "Invalid token: <redacted>"),
            (401, #"{"error":"Invalid token fake/key-1 or fake-key-2"}"#, "Invalid token <redacted> or <redacted>"),
            (200, #"{"error":"Invalid token: fake/key-1"}"#, "Invalid token: <redacted>"),
            (401, "Invalid token: fake/key-1\n", "Invalid token: <redacted>"),
            (401, #"{"detail":"Invalid token: fake\/key-1"}"#, #"{"detail":"Invalid token: <redacted>"}"#),
            (401, #"{"error":"The team blue cannot use fake-value-3-a1b2c3"}"#, "The team blue cannot use <redacted>"),
            // The forms of a character in JSON, in a URL, and in HTML.
            (401, #"{"detail":"fake\u002Fkey-1, fake\u002fkey\u002D1"}"#, #"{"detail":"<redacted>, <redacted>"}"#),
            (401, "/login?token=fake%2Fkey-1&other=fake%2fkey%2D1", "/login?token=<redacted>&other=<redacted>"),
            (401, "<p>fake&#x2F;key-1, fake&#47;key-1, fake&sol;key-1</p>", "<p><redacted>, <redacted>, <redacted></p>"),
        ])
    func removesKeys(status: Int, body: String, message: String) async throws {
        let client = StubServer(.json(body, status: status)).client(headers: [
            "Authorization": "Bearer fake/key-1", "x-api-key": "fake-key-2", "X-Other": "fake-value-3-a1b2c3",
            "X-Team": "blue", "X-Empty-Key": "",
        ])
        let complete = await #expect(throws: Client.Error.self) { try await client.version() }
        let stream = await #expect(throws: Client.Error.self) { try await client.pullModel("m") }
        for error in [complete, stream] {
            #expect(error?.message == message)
            #expect(error?.statusCode == status)
            #expect(error?.description.contains("key-") == false)
            #expect(error?.localizedDescription.contains("key-") == false)
        }
    }

    @Test(
        "The server receives a key without the spaces around it",
        arguments: [
            ["Authorization": "Bearer fake-key-1 "], ["Authorization": "Bearer  fake-key-1"],
            ["Authorization": "Bearer\tfake-key-1"], ["X-API-Key": "fake-key-1 "],
            ["Cookie": "theme=dark; session=fake-key-1; id=1"],
        ])
    func removesKeysWithSpaces(headers: [String: String]) async throws {
        let server = StubServer(.json(#"{"error":"Invalid dark key 'fake-key-1'"}"#, status: 401))
        for client in [server.client(headers: headers), server.client(sessionHeaders: headers)] {
            let error = await #expect(throws: Client.Error.self) { try await client.version() }
            #expect(error?.message == "Invalid dark key '<redacted>'")
        }
    }

    @Test(
        "The name of a header or a cookie, or the form of its value, shows a key",
        arguments: [
            ("Proxy-Authorization", "Basic fake-key-1"), ("X-Auth", "fake-key-1"), ("ApiKey", "fake-key-1"),
            ("X_Access_Token", "fake-key-1"), ("CF-Access-Client-Secret", "fake-key-1"),
            ("X-Session-ID", "fake-key-1"), ("Cookie", "fake-key-1"), ("Cookie", #"a=1; __Host-session="fake-key-1""#),
            ("Cookie", "connect.sid=fake-key-1"), ("Cookie", "JSESSIONID=fake-key-1;theme=dark"),
            ("X-API-Key-2", "fake-key-1"), ("X-Access-Code", "fake-key-1"), ("Cookie", "koa.sess=fake-key-1"),
            // The server can decode the value of a cookie.
            ("Cookie", "session=fake%2Dkey%2D1"),
            // Other names, with a long value that has letters and digits.
            ("X-Gateway", "fake-key-1-a1b2c3"), ("Cookie", "theme=dark; remember=fake-key-1-a1b2c3"),
            ("X-Gateway", "Token fake-key-1-a1b2c3"), ("X-Gateway", "team:fake-key-1-a1b2c3"),
            ("Cookie", "remember=s%3Afake-key-1-a1b2c3"), ("Cookie", "accept_id=fake-key-1-a1b2c3"),
            ("X-Gateway", "fake$key!a1b2c3d4"),
            ("Authorization", #"Digest username="a", response="fake-key-1-a1b2c3""#),
            ("Authorization", "SharedAccessSignature sr=a&sig=fake-key-1-a1b2c3&se=1"),
            // A short key, as a complete word.
            ("X-API-Key", "fake"), ("Authorization", "Bearer fake"), ("Cookie", "session=fake"),
        ])
    func recognizesKeys(name: String, value: String) async throws {
        let keys = ["fake$key!a1b2c3d4", "fake-key-1-a1b2c3", "fake-key-1", "fake"]
        let key = try #require(keys.first { value.replacingOccurrences(of: "%2D", with: "-").contains($0) })
        let body = #"{"detail":"No access for '\#(key)'\n\#(key), a%3D\#(key), or dark llama3.1."}"#
        let client = StubServer(.json(body, status: 401)).client(headers: [name: value])
        let error = await #expect(throws: Client.Error.self) { try await client.version() }
        #expect(
            error?.message
                == #"{"detail":"No access for '<redacted>'\n<redacted>, a%3D<redacted>, or dark llama3.1."}"#)
    }

    @Test(
        "The names of headers and cookies that have a key as their value",
        arguments: [
            "X-Access-Code", "Helicone-Auth", "auth_code", "X-Authentication", "Authorization", "X-Bearer",
            "X-Session-Cookie", "X-Credential", "X-Credentials", "X-JWT", "apikey", "X-Passcode", "X-Passphrase",
            "X-Passwd", "X-Password", "Client-Secret", "PHPSESSID", "laravel_session", "JSESSIONID", "X-Signature",
            "XSRF-TOKEN", "X-OTP", "X-Proxy-Pass", "X-PIN", "X-PSK", "db_pwd", "koa.sess", "connect.sid", "session.sig",
        ])
    func recognizesNames(name: String) {
        for headers in [[name: "fake-key-1"], ["Cookie": "theme=dark; \(name)=fake-key-1"]] {
            let error = Client.Error(.serverError, message: "No dark key fake-key-1")
            #expect(error.redacting(Client.secrets(in: headers)).message == "No dark key <redacted>")
        }
    }

    @Test(
        "Headers that describe a request, and values that are not a key",
        arguments: [
            "User-Agent", "X-Correlation-ID", "X-Forwarded-Host", "X-Default-Model", "Origin", "HTTP-Referer",
            "X-Request-ID", "X-B3-TraceId", "traceparent", "X-Min-Version", "Accept-Patch", "Content-Disposition",
        ].map { [$0: "ordinary-text-2026"] }
            + ["basic", "Bearer", "false", "none", "null", "ollama", "token", "true"].map { ["X-Auth": $0] })
    func recognizesOrdinaryText(headers: [String: String]) {
        for value in headers.values {
            let error = Client.Error(.serverError, message: "No \(value)")
            #expect(error.redacting(Client.secrets(in: headers)).message == "No \(value)")
        }
    }

    @Test("The length of a key", arguments: [
        ("X-API-Key", "abc", "No abc, xabcx"), ("X-API-Key", "abcd", "No <redacted>, xabcdx"),
        ("X-API-Key", "abcdefg", "No <redacted>, xabcdefgx"), ("X-API-Key", "abcdefgh", "No <redacted>, x<redacted>x"),
        ("X-Team", "abcdefghijklmn1", "No abcdefghijklmn1, xabcdefghijklmn1x"),
        ("X-Team", "abcdefghijklmno1", "No <redacted>, x<redacted>x"),
        ("X-Team", "abcdefghijklmnop", "No abcdefghijklmnop, xabcdefghijklmnopx"),
        ("X-Team", "1234567890123456", "No 1234567890123456, x1234567890123456x"),
    ])
    func lengthOfKey(name: String, value: String, message: String) {
        let error = Client.Error(.serverError, message: "No \(value), x\(value)x")
        #expect(error.redacting(Client.secrets(in: [name: value])).message == message)
    }

    @Test("A key can be the start of another key, or have separators and escape sequences")
    func removesRelatedKeys() {
        let headers = [
            "X-API-Key": "fake-key-1", "X-Other-Key": "fake-key-1-long", "X-Session-Cookie": "ZmFrZS1rZXktMQ==",
            "Cookie": "session=fake%2Fkey; id_token=other%6Bey",
        ]
        let keys = [
            "fake-key-1-long", "fake-key-1", "ZmFrZS1rZXktMQ==", "fake%2Fkey", "fake/key", "other%6Bey", "otherkey",
        ]
        let error = Client.Error(.serverError, message: keys.joined(separator: " "))
        #expect(
            error.redacting(Client.secrets(in: headers)).message
                == keys.map { _ in "<redacted>" }.joined(separator: " "))
    }

    @Test("An error keeps ordinary text that is also in a header")
    func keepsOrdinaryText() async throws {
        let headers = [
            "X-Session-Enabled": "1", "X-Team": "production", "X-Model": "llama3.1", "X-Token-Limit": "4096",
            "X-Skip-Auth": "true", "X-Auth-Type": "bearer", "X-Session": "401", "X-API-Key": "test",
            "Authorization": "Bearer ollama", "X-Request-ID": "a1b2c3d4-e5f6-a7b8-c9d0",
            "X-Default-Model": "qwen2.5-coder:32b-instruct-q4_K_M", "HTTP-Referer": "https://app1.example.com/chat",
            "X-Class-ID": "4096", "X-Cache-Bypass": "always", "X-Auth": "none", "X-Basic-Auth": "false",
            "Accept": "application/json", "Accept-Language": "en-US,en;q=0.9,fr;q=0.8",
            "Accept-Patch": "application/vnd.api2+json", "Content-Disposition": "attachment-2026.json",
            "Content-Type": "application/json;charset=utf-8", "User-Agent": "example-app/1.0.0-beta.12",
            "Cookie": "theme=dark; id=1; lang=en; auth=no",
        ]
        let text = """
            401: llama3.1 (production) supports 4096 tokens, 1 image, and application/json. \
            Send a bearer token, not application/json;charset=utf-8 from example-app/1.0.0-beta.12. \
            The dark theme is true in en-US,en;q=0.9,fr;q=0.8. No latest, load-test, test-model, or test.example. \
            Run 'ollama signin' in /usr/share/ollama for qwen2.5-coder:32b-instruct-q4_K_M. \
            The key 'Bearer ollama' is always false, and none of application/vnd.api2+json or attachment-2026.json. \
            Request a1b2c3d4-e5f6-a7b8-c9d0 came from https://app1.example.com/chat.
            """
        let server = StubServer(.json(text, status: 401))
        for client in [server.client(headers: headers), server.client(sessionHeaders: headers)] {
            let error = await #expect(throws: Client.Error.self) { try await client.version() }
            #expect(error?.message == text)
        }
    }

    @Test("Characters that have a meaning in a regular expression")
    func removesKeysWithSymbols() {
        let key = #"a.b*(c)[d]|e^f$g\h"i+j{2}?&<é>"#
        let error = Client.Error(.serverError, message: "Key \(key), a.bb*(c)")
        #expect(error.redacting([key]).message == "Key <redacted>, a.bb*(c)")

        let json = String(decoding: try! JSONEncoder().encode([key]), as: UTF8.self)
        let url = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        for text in [json, url] {
            let error = Client.Error(.serverError, message: "Key \(text)")
            #expect(error.redacting([key]).message.replacingOccurrences(of: #"["<redacted>"]"#, with: "<redacted>") == "Key <redacted>")
        }
    }

    @Test("A gateway can send the address of its sign-in page with an error")
    func keepsTextOfErrorWithLocation() async throws {
        let error = try await error(
            .json("Your subscription ended.", status: 403, headers: ["Location": "/login"]))
        #expect(error.message == "Your subscription ended.")
    }

    @Test("The address of a redirect can contain a password or a key")
    func removesKeysFromRedirect() throws {
        let response = try #require(
            HTTPURLResponse(
                url: URL(string: "http://user:fake-key-1@example.invalid/ollama/api/copy")!, statusCode: 307,
                httpVersion: nil, headerFields: ["Location": "/api/copy?token=fake-key-2#fake-key-3"]))
        #expect(
            Client.Error(body: Data(), response: response).message
                == "The client did not follow a redirect to http://example.invalid/api/copy.")
    }

    @Test("A key in a response that the client cannot decode")
    func removesKeysFromDecodingError() async throws {
        let body = #"{"model":"m","created_at":"fake-key-1","response":"","done":true}"#
        let client = StubServer(.json(body)).client(headers: ["Authorization": "Bearer fake-key-1"])
        let complete = await #expect(throws: Client.Error.self) {
            try await client.generate(model: "m", prompt: "")
        }
        let stream = await #expect(throws: Client.Error.self) {
            for try await _ in client.generateStream(model: "m", prompt: "") {}
        }
        for error in [complete, stream] {
            let error = try #require(error)
            #expect(error.code == .decodingFailed)
            #expect(error.message.contains("Invalid date: <redacted>"))
            #expect(error.underlyingError is DecodingError)
            #expect(!"\(error) \(error.underlyingError as Any)".contains("fake-key-1"))
        }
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
        { _ = try await $0.blobExists("sha256:1") },
        { try await $0.uploadBlob(Data()) },
        { try await $0.uploadBlob(contentsOf: URL(filePath: "/dev/null")) },
    ]

    @Test(arguments: requests.indices)
    func cancelledRequestThrowsCancellationError(index: Int) async throws {
        let server = StubServer { request in
            // The client uploads a file if the server does not have it.
            request.method == "HEAD" && index > 6 ? .init(status: 404) : .init(staysOpen: true)
        }
        let task = Task { try await Self.requests[index](server.client()) }
        while server.requests.count < (index > 6 ? 2 : 1) { try await Task.sleep(for: .milliseconds(1)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(server.requests.last?.method == (index > 6 ? "POST" : server.requests.first?.method))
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

    @Test("A task that is already cancelled does not read the file of an upload")
    func cancelledTaskReadsNothing() async {
        let server = StubServer(.json(""))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            // To open this file, or to calculate its digest, is an error.
            try await server.client().uploadBlob(contentsOf: URL(filePath: "/missing/\(UUID())"))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(server.requests.isEmpty)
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
