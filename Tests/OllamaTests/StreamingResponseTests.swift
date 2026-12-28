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

    enum Cancellation: CaseIterable {
        case beforeFirstObject
        case betweenObjects
        case whileWaiting
    }

    @Test(.timeLimit(.minutes(1)), arguments: Cancellation.allCases)
    func cancelledTaskThrows(cancellation: Cancellation) async throws {
        let line = #"{"model":"fixture","created_at":"2026-11-01T00:00:00Z","response":"hello","done":false}"#
        let server = StubServer(.lines([line], staysOpen: true))
        let stream = server.client().generateStream(model: "fixture", prompt: "offline")
        let (received, receivedContinuation) = AsyncStream.makeStream(of: Void.self)

        let task = Task {
            if cancellation == .beforeFirstObject {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            for try await _ in stream {
                if cancellation == .betweenObjects {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                receivedContinuation.yield()
            }
        }
        if cancellation == .whileWaiting {
            for await _ in received { break }
            task.cancel()
        }

        await #expect(throws: CancellationError.self) { try await task.value }
    }

    enum End: CaseIterable {
        case breakFromStream
        case breakFromVariable
        case releaseOfIterator
        case releaseOfStream
    }

    @Test(.timeLimit(.minutes(1)), arguments: End.allCases)
    func endOfIterationClosesTheConnection(end: End) async throws {
        let line = #"{"model":"fixture","created_at":"2026-11-01T00:00:00Z","response":"hello","done":false}"#
        let server = StubServer(.lines([line], staysOpen: true))
        let client = server.client()
        var stream: Client.ResponseStream<Client.GenerateResponse>?

        switch end {
        case .breakFromStream:
            for try await _ in client.generateStream(model: "fixture", prompt: "offline") { break }
        case .breakFromVariable:
            stream = client.generateStream(model: "fixture", prompt: "offline")
            for try await _ in stream! { break }
        case .releaseOfIterator:
            stream = client.generateStream(model: "fixture", prompt: "offline")
            var iterator = stream?.makeAsyncIterator()
            _ = try await iterator?.next()
            iterator = nil
        case .releaseOfStream:
            stream = client.generateStream(model: "fixture", prompt: "offline")
            while server.requests.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
            stream = nil
        }

        while server.stoppedCount == 0 { try await Task.sleep(for: .milliseconds(1)) }
        #expect((stream == nil) == (end == .breakFromStream || end == .releaseOfStream))
    }

    @Test("A stream has one reader, also if its buffer contains objects", arguments: [0, 1, 3], [true, false])
    func secondReaderThrows(objects: Int, isFromServer: Bool) async throws {
        let states = ["pulling manifest", "verifying", "success"]
        let stream: Client.ResponseStream<Status>
        if isFromServer {
            let server = StubServer(.lines(states.map { #"{"status":"\#($0)"}"# }))
            stream = server.client().statusStream()
            // The stream is complete before the first reader starts.
            while server.stoppedCount == 0 { try await Task.sleep(for: .milliseconds(1)) }
        } else {
            stream = Client.ResponseStream { continuation in
                for status in states { continuation.yield(Status(status: status)) }
                continuation.finish()
            }
        }
        let copy = stream

        do {
            var iterator = stream.makeAsyncIterator()
            for state in states.prefix(objects) { #expect(try await iterator.next()?.status == state) }

            // A second reader does not stop the first one.
            await #expect(throws: CancellationError.self) { for try await _ in copy {} }
            if objects == 1 { #expect(try await iterator.next()?.status == states[1]) }
            if objects == 3 { #expect(try await iterator.next() == nil) }
        }

        for other in [stream, copy] {
            await #expect(throws: CancellationError.self) {
                for try await _ in other { Issue.record("The stream has a different reader") }
            }
            await #expect(throws: CancellationError.self) { try await other.first { _ in true } }
        }
        var iterator = stream.makeAsyncIterator()
        await #expect(throws: CancellationError.self) { try await iterator.next() }
        await #expect(throws: CancellationError.self) { try await iterator.next() }
    }

    @available(macOS 15, *)
    @Test("The function that a loop calls if the app requires a new system rejects a second reader")
    func secondReaderWithIsolation() async throws {
        let stream = Client.ResponseStream { continuation in
            continuation.yield(1)
            continuation.finish()
        }
        _ = stream.makeAsyncIterator()
        var iterator = stream.makeAsyncIterator()
        await #expect(throws: CancellationError.self) { try await iterator.next(isolation: #isolation) }
    }

    @Test("Only one of many tasks reads a stream")
    func simultaneousReaders() async throws {
        for _ in 0..<50 {
            let stream = Client.ResponseStream { continuation in
                for number in 0..<10 { continuation.yield(number) }
                continuation.finish()
            }
            let counts = await withTaskGroup(of: Int.self) { group in
                for _ in 0..<8 {
                    group.addTask { (try? await stream.reduce(0) { count, _ in count + 1 }) ?? 0 }
                }
                return await group.reduce(into: []) { $0.append($1) }
            }
            #expect(counts.sorted() == [0, 0, 0, 0, 0, 0, 0, 10])
        }
    }

    @Test("A stream from a program, such as a test")
    func streamWithoutServer() async throws {
        let stream = Client.ResponseStream { continuation in
            for status in ["pulling manifest", "success"] {
                continuation.yield(Status(status: status))
            }
            continuation.finish()
        }
        let states = try await stream.map(\.status).reduce(into: []) { $0.append($1) }
        #expect(states == ["pulling manifest", "success"])
    }

    @Test("A cancelled loop does not read the objects in the buffer")
    func cancelledLoopStops() async throws {
        let line = #"{"model":"m","created_at":"2026-11-01T00:00:00Z","response":"hello","done":false}"#
        let last = #"{"model":"m","created_at":"2026-11-01T00:00:00Z","response":"","done":true}"#
        let server = StubServer(.lines(Array(repeating: line, count: 100) + [last]))
        let stream = server.client().generateStream(model: "m", prompt: "")
        while server.stoppedCount == 0 { try await Task.sleep(for: .milliseconds(1)) }

        let task = Task {
            var count = 0
            do {
                for try await _ in stream {
                    count += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                return (count, nil as (any Error)?)
            } catch {
                return (count, error)
            }
        }
        let (count, error) = await task.value
        #expect(count == 1)
        #expect(error is CancellationError)
    }

    @Test("A slow loop receives each object of a long stream")
    func slowLoop() async throws {
        let expected = (0..<1000).map(String.init) + ["success"]
        let server = StubServer(.lines(expected.map { #"{"status":"\#($0)"}"# }))
        let stream = server.client().statusStream()
        while server.stoppedCount == 0 { try await Task.sleep(for: .milliseconds(1)) }

        let states = try await stream.map(\.status).reduce(into: []) { $0.append($1) }
        #expect(states == expected)

        let program = Client.ResponseStream { continuation in
            for number in 0..<1000 { continuation.yield(number) }
            continuation.finish()
        }
        #expect(try await program.reduce(0) { count, _ in count + 1 } == 1000)
    }

    @available(macOS 15, *)
    @Test("The function that a loop calls if the app requires a new system")
    func nextWithIsolation() async throws {
        let server = StubServer(.lines([#"{"status":"pulling manifest"}"#, #"{"status":"success"}"#]))
        var iterator = server.client().statusStream().makeAsyncIterator()

        #expect(try await iterator.next(isolation: #isolation)?.status == "pulling manifest")
        #expect(try await iterator.next(isolation: #isolation)?.status == "success")
        #expect(try await iterator.next(isolation: #isolation) == nil)
    }

    @Test("A stream from a program behaves as a stream from a server")
    func cancelledStreamWithoutServer() async throws {
        let (started, startedContinuation) = AsyncStream.makeStream(of: Void.self)
        let stream = Client.ResponseStream { continuation in
            continuation.yield(Status(status: "pulling manifest"))
        }
        let task = Task {
            for try await _ in stream { startedContinuation.yield() }
        }
        for await _ in started { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @MainActor
    @Test
    func mainActorReadsStream() async throws {
        let line = #"{"status":"success"}"#
        let stream = StubServer(.lines([line])).client().statusStream()
        var states: [String] = []
        for try await progress in stream {
            MainActor.assertIsolated()
            states.append(progress.status)
        }
        #expect(states == ["success"])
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
            for try await response in client.chatStream(model: "fixture", messages: [.user("offline")]) {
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

/// An object with only a status.
private struct Status: Decodable, Sendable {
    var status: String
}

extension Client {
    /// A stream that is complete after the status `success`.
    fileprivate func statusStream() -> ResponseStream<Status> {
        fetchStream(.post, "/api/test", params: [:]) { $0.status == "success" }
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
