import Foundation
import Testing

@testable import Ollama

@Suite(.timeLimit(.minutes(1)))
struct StreamingResponseTests {
    @Test(arguments: ["lf", "crlf", "eof", "single", "chunked"])
    func preservesCompleteResponses(mode: String) async throws {
        for chat in [false, true] {
            let result = try await responses(mode: mode, chat: chat)
            #expect(result.text == (mode == "single" ? [" world 🦙"] : ["hello", " world 🦙"]))
            #expect(result.done.last == true)
            #expect(result.counts.last == 17)
        }
    }

    @Test(arguments: ["empty", "unfinished"])
    func streamWithoutLastObjectIsReported(mode: String) async throws {
        for chat in [false, true] {
            let error = await #expect(throws: Client.Error.self) {
                try await responses(mode: mode, chat: chat)
            }
            #expect(error?.code == .incompleteStream)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func readsLongLines() async throws {
        let text = String(repeating: "a", count: 2_000_000)
        let server = StubServer(
            .lines([
                #"{"model":"m","created_at":"2026-11-01T00:00:00Z","response":"\#(text)","done":true}"#
            ]))

        var lengths: [Int] = []
        for try await chunk in server.client().generateStream(model: "m", prompt: "") {
            lengths.append(chunk.response.count)
        }
        #expect(lengths == [2_000_000])
    }

    @Test("A connection that closes in the middle of a line", arguments: ["cut-tail", "cut-last"])
    func cutLineIsAnIncompleteStream(mode: String) async {
        for chat in [false, true] {
            let error = await #expect(throws: Client.Error.self) {
                try await responses(mode: mode, chat: chat)
            }
            #expect(error?.code == .incompleteStream)
            #expect(error?.statusCode == 200)
            #expect(error?.underlyingError is DecodingError)
        }
    }

    @Test(arguments: ["bad-line", "other-tail"])
    func invalidJSONIsReported(mode: String) async {
        for chat in [false, true] {
            let error = await #expect(throws: Client.Error.self) {
                try await responses(mode: mode, chat: chat)
            }
            #expect(error?.code == .decodingFailed)
            #expect(error?.underlyingError is DecodingError)
        }
    }

    @Test(arguments: ["network-error", "cancelled"])
    func transportFailureIsNotTreatedAsEOF(mode: String) async {
        for chat in [false, true] {
            do {
                _ = try await responses(mode: mode, chat: chat)
                Issue.record("Expected a transport failure for \(mode), chat=\(chat)")
            } catch let error as URLError {
                #expect(error.code == (mode == "cancelled" ? .cancelled : .networkConnectionLost))
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }

    @Test
    func HTTPErrorRemainsAResponseError() async {
        for chat in [false, true] {
            let error = await #expect(throws: Client.Error.self) {
                try await responses(mode: "http-error", chat: chat)
            }
            #expect(error?.code == .serverError)
            #expect(error?.statusCode == 400)
            #expect(error?.message == "fixture failure")
        }
    }

    @Test("The body of an error can continue without an end", .timeLimit(.minutes(1)))
    func readsStartOfLongError() async throws {
        let server = StubServer(
            StubServer.Response(
                status: 502, chunks: [Data(repeating: UInt8(ascii: "x"), count: 3 << 20)],
                staysOpen: true))
        let error = await #expect(throws: Client.Error.self) {
            for try await _ in server.client().generateStream(model: "m", prompt: "") {}
        }
        #expect(error?.statusCode == 502)
        #expect(error?.message.count == 1 << 20)
    }

    @Test("Text that contains an error object is not an error")
    func acceptsErrorInText() async throws {
        let server = StubServer(
            .lines([
                #"{"model":"m","created_at":"2026-11-01T00:00:00Z","response":"{\"error\":\"x\"}","done":false,"error":""}"#,
                #"{"model":"m","created_at":"2026-11-01T00:00:00Z","response":"\"error\"","done":true}"#,
            ]))
        var text = ""
        for try await chunk in server.client().generateStream(model: "m", prompt: "") {
            text += chunk.response
        }
        #expect(text == #"{"error":"x"}"error""#)
    }

    @Test(arguments: ["stream-error", "stream-error-eof", "mixed-error", "mixed-error-last"])
    func reportsProviderErrorAfterPartialResponse(mode: String) async {
        for chat in [false, true] {
            let error = await #expect(throws: Client.Error.self) {
                try await responses(mode: mode, chat: chat)
            }
            #expect(error?.code == .serverError)
            #expect(error?.statusCode == 200)
            #expect(error?.message == "fixture failure")
        }
    }

    private func responses(mode: String, chat: Bool) async throws -> (
        text: [String], done: [Bool], counts: [Int?]
    ) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StreamingFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = Client(session: session, host: URL(string: "https://\(mode).invalid")!)
        var text: [String] = []
        var done: [Bool] = []
        var counts: [Int?] = []
        if chat {
            for try await response in try client.chatStream(model: "fixture", messages: [.user("offline")]) {
                text.append(response.message.content)
                done.append(response.done)
                counts.append(response.evalCount)
            }
        } else {
            for try await response in client.generateStream(model: "fixture", prompt: "offline") {
                text.append(response.response)
                done.append(response.done)
                counts.append(response.evalCount)
            }
        }
        return (text, done, counts)
    }
}

private final class StreamingFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let mode = url.host!.replacingOccurrences(of: ".invalid", with: "")
        let chat = url.path == "/api/chat"
        func line(_ text: String, done: Bool) -> String {
            var value: [String: Any] = [
                "model": "fixture", "created_at": "2026-11-01T00:00:00Z", "done": done,
            ]
            if chat {
                value["message"] = ["role": "assistant", "content": text]
            } else {
                value["response"] = text
            }
            if done { value["eval_count"] = 17 }
            let data = try! JSONSerialization.data(withJSONObject: value)
            return String(decoding: data, as: UTF8.self)
        }
        let first = line("hello", done: false)
        let last = line(" world 🦙", done: true)
        let body: String
        switch mode {
        case "lf": body = first + "\n" + last + "\n"
        case "crlf": body = first + "\r\n" + last + "\r\n"
        case "single": body = last
        case "empty": body = ""
        case "unfinished": body = first + "\n"
        case "http-error": body = #"{"error":"fixture failure"}"#
        case "stream-error", "stream-error-eof":
            body = first + "\n" + #"{"error":"fixture failure"}"# + (mode == "stream-error" ? "\n" : "")
        case "mixed-error", "mixed-error-last":
            let object = mode == "mixed-error" ? first : last
            body = first + "\n" + object.dropLast() + #","error":"fixture failure"}"# + "\n"
        case "cut-tail": body = first + "\n" + last.prefix(30)
        case "cut-last": body = first + "\n" + last + "\n" + first.prefix(30)
        case "other-tail": body = first + "\n" + #"{"unexpected":true}"#
        case "bad-line": body = "{broken}\n"
        default: body = first + "\n" + last
        }
        let response = HTTPURLResponse(
            url: url, statusCode: mode == "http-error" ? 400 : 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/x-ndjson"]
        )!
        client!.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if mode == "chunked" {
            for byte in body.utf8 { client!.urlProtocol(self, didLoad: Data([byte])) }
        } else {
            client!.urlProtocol(self, didLoad: Data(body.utf8))
        }
        if mode == "network-error" || mode == "cancelled" {
            let code: URLError.Code = mode == "cancelled" ? .cancelled : .networkConnectionLost
            client!.urlProtocol(self, didFailWithError: URLError(code))
        } else {
            client!.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
