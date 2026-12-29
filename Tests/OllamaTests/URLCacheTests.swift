#if canImport(Network)
    import Foundation
    import Testing

    @testable import Ollama

    @MainActor
    @Suite(.serialized, .timeLimit(.minutes(1)))
    struct URLCacheTests {
        /// The kinds of requests that the client sends.
        enum Operation: CaseIterable {
            case get, post, stream

            var path: String { self == .get ? "/api/version" : "/api/generate" }

            @MainActor
            func run(with client: Client) async throws {
                switch self {
                case .get:
                    #expect(try await client.version().version == "answer")
                case .post:
                    let response = try await client.generate(model: "m", prompt: "prompt")
                    #expect(response.response == "answer")
                case .stream:
                    var text = ""
                    for try await response in client.generateStream(model: "m", prompt: "prompt") {
                        text += response.response
                    }
                    #expect(text == "answer")
                }
            }
        }

        /// Answers each request from the client. The responses have no `Cache-Control` field.
        nonisolated private static func response(to request: LocalServer.Request) -> LocalServer.Response {
            func line(_ text: String, done: Bool) -> String {
                #"{"model":"m","created_at":"2026-12-01T00:00:00Z","response":"\#(text)","done":\#(done)}"# + "\n"
            }
            var response = LocalServer.Response(headers: ["Content-Type": "application/json"])
            if request.path.hasSuffix("/api/version") {
                response.chunks = [#"{"version":"answer"}"#]
            } else if request.body.contains(#""stream":true"#) {
                response.chunks = [line("ans", done: false), line("wer", done: true)]
            } else {
                response.chunks = [line("answer", done: true)]
            }
            return response
        }

        @Test
        func defaultSessionHasNoCache() {
            #expect(Client(host: Client.defaultHost).session.configuration.urlCache == nil)
            #expect(Client.default.session.configuration.urlCache == nil)
        }

        @Test(arguments: [nil, 301, 307, 308], Operation.allCases)
        func skipsCacheOfSession(redirect: Int?, operation: Operation) async throws {
            let server = try await LocalServer { request in
                if let redirect, !request.path.hasPrefix("/moved") {
                    return .init(status: redirect, headers: ["Location": "/moved\(request.path)"])
                }
                // URLSession changes the method for the status 301, so the path alone gives the answer.
                return Self.response(to: request)
            }
            defer { server.stop() }
            let cache = try TemporaryCache()
            defer { cache.remove() }

            try await operation.run(with: Client(session: cache.makeSession(key: "secret"), host: server.url))

            #expect(server.requests.count == (redirect == nil ? 1 : 2))
            #expect(server.requests.allSatisfy { $0.headers["authorization"] == "secret" })
            if operation != .get { #expect(server.requests[0].body.contains("prompt")) }
            let contents = try await cache.contents()
            for text in ["secret", "prompt", "answer", operation.path] {
                #expect(contents.range(of: Data(text.utf8)) == nil, "The cache contains \(text)")
            }
        }

        @Test("The client does not update an entry that another request stored")
        func ignoresExistingEntry() async throws {
            let server = try await LocalServer { request in
                var response = Self.response(to: request)
                response.headers["ETag"] = #""1""#
                if request.headers["if-none-match"] != nil { (response.status, response.chunks) = (304, []) }
                return response
            }
            defer { server.stop() }
            let cache = try TemporaryCache()
            defer { cache.remove() }

            let url = server.url.appendingPathComponent("api/version")
            _ = try await cache.makeSession(key: "other").data(from: url)
            #expect(try await cache.contents().range(of: Data("other".utf8)) != nil)

            let client = Client(session: cache.makeSession(key: "secret"), host: server.url)
            try await Operation.get.run(with: client)
            try await Operation.get.run(with: client)

            #expect(server.requests.count == 3)
            #expect(server.requests.allSatisfy { $0.headers["if-none-match"] == nil })
            #expect(try await cache.contents().range(of: Data("secret".utf8)) == nil)
        }
    }

    /// A URL cache with its files in a temporary directory.
    private struct TemporaryCache {
        private let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("URLCacheTests-\(UUID().uuidString)")
        private let cache: URLCache

        init() throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            cache = URLCache(memoryCapacity: 1_000_000, diskCapacity: 10_000_000, directory: directory)
        }

        func remove() {
            try? FileManager.default.removeItem(at: directory)
        }

        /// Creates a session that stores responses, and sends a key with each request.
        func makeSession(key: String) -> URLSession {
            let configuration = URLSessionConfiguration.default
            configuration.urlCache = cache
            configuration.httpAdditionalHeaders = ["Authorization": key]
            return URLSession(configuration: configuration)
        }

        /// The content of all files, after the cache wrote each earlier entry.
        func contents() async throws -> Data {
            // The cache writes its entries in order, so the entry of a plain request is the last one.
            let server = try await LocalServer { _ in .init(chunks: ["{}"]) }
            defer { server.stop() }
            let marker = UUID().uuidString
            _ = try await makeSession(key: marker).data(from: server.url)

            while files().range(of: Data(marker.utf8)) == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            // An entry can move to a different file during a read.
            return files() + files()
        }

        private func files() -> Data {
            let urls = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
            var contents = Data()
            while let url = urls?.nextObject() as? URL {
                if let data = try? Data(contentsOf: url) { contents.append(data) }
            }
            return contents
        }
    }
#endif
