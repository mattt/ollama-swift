#if canImport(Network)
    import Foundation
    import Testing

    @testable import Ollama

    @Suite(.timeLimit(.minutes(1)))
    struct RedirectTests {
        private static let headers = ["Authorization": "Bearer fake-key-1", "X-API-Key": "fake-key-2"]

        /// The kinds of requests that the client sends.
        enum Operation: CaseIterable {
            case get, post, stream, delete, upload, fileUpload

            func run(with client: Client) async throws {
                switch self {
                case .get: _ = try await client.version()
                case .post: _ = try await client.copyModel(source: "prompt", destination: "b")
                case .stream: try await client.pullModel("prompt")
                case .delete: try await client.deleteModel("prompt")
                case .upload: try await client.uploadBlob(Data("prompt".utf8))
                case .fileUpload:
                    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                    try Data("prompt".utf8).write(to: file)
                    defer { try? FileManager.default.removeItem(at: file) }
                    try await client.uploadBlob(contentsOf: file)
                }
            }
        }

        /// Two servers: the first one redirects each request to the second one or to itself.
        private struct Servers {
            let first: LocalServer
            let second: LocalServer

            /// - Parameter host: The host name of the second server, or `nil` to stay on the first server.
            init(status: Int, host: String?) async throws {
                let answer = LocalServer.Response(chunks: [#"{"version":"0.40.26","status":"success"}"# + "\n"])
                let second = try await LocalServer { _ in answer }
                let base = host.map { "http://\($0):\(second.url.port!)" } ?? ""
                self.second = second
                self.first = try await LocalServer { request in
                    if request.path.hasPrefix("/moved") { return answer }
                    // The server does not have the file of an upload.
                    if request.method == "HEAD" { return .init(status: 404) }
                    return .init(status: status, headers: ["Location": "\(base)/moved\(request.path)"])
                }
            }

            func stop() {
                first.stop()
                second.stop()
            }
        }

        @Test("Another origin does not receive a key or a body", arguments: [301, 302, 303, 307, 308], Operation.allCases)
        func otherOrigin(status: Int, operation: Operation) async throws {
            // The first server has the host 127.0.0.1 and another port.
            for host in ["127.0.0.1", "localhost"] {
                let servers = try await Servers(status: status, host: host)
                defer { servers.stop() }
                let client = Client(host: servers.first.url, headers: Self.headers)
                let error: (any Error)?
                do {
                    try await operation.run(with: client)
                    error = nil
                } catch let failure {
                    error = failure
                }

                for request in servers.second.requests {
                    #expect(request.headers["authorization"] == nil)
                    #expect(request.headers["x-api-key"] == nil)
                    #expect(request.headers["cache-control"] == "no-store")
                    #expect(request.body.isEmpty)
                }
                // `URLSession` changes the method to GET for the status 303,
                // and for the statuses 301 and 302 if the method is POST.
                // The other operations cannot use the answer to such a request.
                let canFollow = operation == .get || (operation == .stream && status <= 303)
                if !canFollow {
                    #expect(servers.second.requests.isEmpty)
                    let error = try #require(error as? Client.Error)
                    #expect(error.code == .serverError)
                    #expect(error.statusCode == status)
                    #expect(error.message.hasPrefix("The client did not follow a redirect to http://\(host):"))
                } else {
                    #expect(servers.second.requests.count == 1)
                    #expect(error == nil)
                }
            }
        }

        /// Addresses of other endpoints. Most of them end like the address of the request.
        private static func otherEndpoints(for path: String) -> [String] {
            let parts = path.split(separator: "/")
            let name = parts[parts.count - 1]
            return [
                "/login", "/login/\(name)", "/login/\(parts.dropFirst().joined(separator: "/"))",
                "/api/login/\(name)", "/login%2Fapi/\(name)", "\(path)/login", "/login?next=\(path)",
            ]
        }

        @Test(
            "The status 200 of a different endpoint is not a sign of success",
            arguments: [301, 302, 303, 307, 308],
            [
                (Operation.post, "POST"), (.delete, "DELETE"), (.upload, "HEAD"), (.upload, "POST"),
                (.fileUpload, "POST"),
            ])
        func differentEndpoint(status: Int, step: (operation: Operation, method: String)) async throws {
            for index in Self.otherEndpoints(for: "/api/copy").indices {
                let server = try await LocalServer { request in
                    if request.path.contains("login") { return .init() }
                    // The server does not have the file of an upload.
                    guard request.method == step.method else { return .init(status: 404) }
                    let location = Self.otherEndpoints(for: request.path)[index]
                    return .init(status: status, headers: ["Location": location])
                }
                defer { server.stop() }

                let error = await #expect(throws: Client.Error.self) {
                    try await step.operation.run(with: Client(host: server.url))
                }
                #expect(error?.statusCode == status)
                #expect(error?.message.hasPrefix("The client did not follow a redirect to ") == true)
                #expect(server.requests.last?.method == step.method)
                #expect(!server.requests.contains { $0.path.contains("login") })
            }
        }

        @Test(
            "A redirect can change the base path of a proxy",
            arguments: [("", "/moved"), ("/ollama", ""), ("/ollama", "/a/b"), ("/api", "")], ["", "/", "?a=1"])
        func basePath(paths: (old: String, new: String), end: String) async throws {
            for operation in [Operation.post, .delete, .upload, .fileUpload] {
                let server = try await LocalServer { request in
                    guard request.path.hasPrefix("\(paths.old)/api/") else {
                        // The server does not have the file of an upload.
                        return request.method == "HEAD"
                            ? .init(status: 404) : .init(chunks: [#"{"status":"success"}"#])
                    }
                    let endpoint = request.path.dropFirst(paths.old.count).replacingOccurrences(of: ":", with: "%3A")
                    return .init(status: 307, headers: ["Location": paths.new + endpoint + end])
                }
                defer { server.stop() }

                try await operation.run(with: Client(host: server.url.appending(path: paths.old)))
                let request = try #require(server.requests.last)
                #expect(request.path.hasPrefix("\(paths.new)/api/"))
                #expect(request.body.contains("prompt"))
            }
        }

        @Test(
            "The rules for a second redirect apply to the first address",
            arguments: [Operation.post, .delete, .upload])
        func secondRedirect(operation: Operation) async throws {
            let server = try await LocalServer { request in
                if request.path.hasPrefix("/b/") {
                    // The server does not have the file of an upload.
                    return request.method == "HEAD" ? .init(status: 404) : .init(chunks: [#"{"status":"success"}"#])
                }
                let location = request.path.hasPrefix("/a/") ? "/b" + request.path.dropFirst(2) : "/a" + request.path
                return .init(status: 307, headers: ["Location": location])
            }
            defer { server.stop() }

            try await operation.run(with: Client(host: server.url))
            let request = try #require(server.requests.last)
            #expect(request.path.hasPrefix("/b/api/"))
            #expect(request.body.contains("prompt"))
        }

        @Test("A key does not come back for a second address of another origin")
        func secondRedirectOfOtherOrigin() async throws {
            let other = try await LocalServer { request in
                request.path == "/last"
                    ? .init(chunks: [#"{"version":"0.40.26"}"#]) : .init(status: 307, headers: ["Location": "/last"])
            }
            defer { other.stop() }
            let server = try await LocalServer { _ in .init(status: 307, headers: ["Location": "\(other.url)/first"]) }
            defer { server.stop() }
            // The delegate adds the key to each request.
            let delegate = SessionDelegate { request in
                var request = request
                request.setValue("fake-key-2", forHTTPHeaderField: "X-API-Key")
                return request
            }
            let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
            _ = try await Client(session: session, host: server.url, headers: Self.headers).version()

            #expect(other.requests.map(\.path) == ["/first", "/last"])
            #expect(other.requests.allSatisfy { $0.headers["x-api-key"] == nil })
        }

        @Test("The same origin receives the complete request", arguments: [307, 308], Operation.allCases)
        func sameOrigin(status: Int, operation: Operation) async throws {
            let servers = try await Servers(status: status, host: nil)
            defer { servers.stop() }
            try await operation.run(with: Client(host: servers.first.url, headers: Self.headers))

            let request = try #require(servers.first.requests.last)
            #expect(request.path.hasPrefix("/moved"))
            #expect(request.headers["x-api-key"] == "fake-key-2")
            #expect(request.headers["cache-control"] == "no-store")
            #expect(request.body.contains("prompt") == (operation != .get))
        }

        /// A delegate that does not conform to `URLSessionTaskDelegate`, although it has a method of it.
        private final class SessionDelegate: NSObject, URLSessionDelegate, Sendable {
            let answer: @Sendable (URLRequest) -> URLRequest?

            init(answer: @escaping @Sendable (URLRequest) -> URLRequest?) {
                self.answer = answer
            }

            @objc(URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:)
            func redirect(
                _ session: URLSession, task: URLSessionTask, response: HTTPURLResponse, request: URLRequest,
                completionHandler: @escaping @Sendable (URLRequest?) -> Void
            ) {
                completionHandler(answer(request))
            }
        }

        private func client(
            of servers: Servers, answer: @escaping @Sendable (URLRequest) -> URLRequest?
        ) -> Client {
            let session = URLSession(
                configuration: .ephemeral, delegate: SessionDelegate(answer: answer), delegateQueue: nil)
            return Client(session: session, host: servers.first.url, headers: Self.headers)
        }

        @Test("The delegate of the caller's session can refuse a redirect", arguments: Operation.allCases)
        func delegateRefuses(operation: Operation) async throws {
            let servers = try await Servers(status: 307, host: nil)
            defer { servers.stop() }

            let error = await #expect(throws: Client.Error.self) {
                try await operation.run(with: client(of: servers) { _ in nil })
            }
            #expect(error?.statusCode == 307)
            #expect(!servers.first.requests.contains { $0.path.hasPrefix("/moved") })
        }

        @Test("The delegate of the caller's session can change a redirected request")
        func delegateChangesRequest() async throws {
            let servers = try await Servers(status: 307, host: "localhost")
            defer { servers.stop() }
            let answer: @Sendable (URLRequest) -> URLRequest? = { request in
                // The delegate receives the request that the client sends.
                guard request.value(forHTTPHeaderField: "X-API-Key") == nil else { return nil }
                var request = request
                request.setValue("fake-key-2", forHTTPHeaderField: "X-API-Key")
                request.setValue("Bearer other-key", forHTTPHeaderField: "Authorization")
                request.setValue(nil, forHTTPHeaderField: "Cache-Control")
                return request
            }
            _ = try await client(of: servers, answer: answer).version()

            let request = try #require(servers.second.requests.last)
            #expect(request.headers["x-api-key"] == nil)
            #expect(request.headers["authorization"] == "Bearer other-key")
            #expect(request.headers["cache-control"] == "no-store")

            // The delegate cannot send a body to another origin.
            await #expect(throws: Client.Error.self) {
                try await client(of: servers, answer: answer).deleteModel("prompt")
            }
            #expect(servers.second.requests.count == 1)
        }

        @Test(
            "Each request has the directive no-store, and the session does not store the response",
            arguments: [
                (nil, "no-store"), ("", "no-store"), ("no-store", "no-store"),
                ("no-transform", "no-store, no-transform"), ("max-age=0 , No-Store", "max-age=0 , No-Store"),
                // These values contain the text, but not the directive.
                ("x-no-store", "no-store, x-no-store"), ("no-store=1", "no-store, no-store=1"),
                (#"private="a, no-store""#, #"no-store, private="a, no-store""#),
                (#"private="a, no-store"#, #"no-store, private="a, no-store"#),
                (#"private="a\", no-store, b""#, #"no-store, private="a\", no-store, b""#),
            ], [false, true])
        func skipsCache(directives: (value: String?, sent: String), hasDelegate: Bool) async throws {
            let delegate = SessionDelegate { request in
                var request = request
                request.setValue(nil, forHTTPHeaderField: "Cache-Control")
                request.cachePolicy = .useProtocolCachePolicy
                return request
            }
            let headers = directives.value.map { ["cache-control": $0] } ?? [:]
            // The second server has the host 127.0.0.1 and another port.
            for host in [nil, "127.0.0.1"] {
                // `URLSession` changes the method to GET for this status, so each request can go to another origin.
                let servers = try await Servers(status: 303, host: host)
                defer { servers.stop() }
                let cache = URLCache(memoryCapacity: 1_000_000, diskCapacity: 0, directory: nil)
                let configuration = URLSessionConfiguration.default
                configuration.urlCache = cache
                let session = URLSession(
                    configuration: configuration, delegate: hasDelegate ? delegate : nil, delegateQueue: nil)
                let client = Client(session: session, host: servers.first.url, headers: headers)
                for operation in [Operation.get, .stream] { try await operation.run(with: client) }

                let requests = servers.first.requests + servers.second.requests
                #expect(requests.count == 4)
                for request in requests {
                    // Another origin does not receive the directives of the caller.
                    let keepsDirectives = !request.path.hasPrefix("/moved") || (host == nil && !hasDelegate)
                    #expect(request.headers["cache-control"] == (keepsDirectives ? directives.sent : "no-store"))
                }

                // The session stores its entries in order, and it stores the response to a plain request.
                let last = servers.second.url.appending(path: "plain")
                _ = try await session.data(from: last)
                while cache.cachedResponse(for: URLRequest(url: last)) == nil {
                    try await Task.sleep(for: .milliseconds(10))
                }
                for server in [servers.first, servers.second] {
                    for request in requests {
                        let url = server.url.appending(path: request.path)
                        #expect(cache.cachedResponse(for: URLRequest(url: url)) == nil)
                    }
                }
            }
        }

        @Test(
            "Addresses that a request with a body follows",
            arguments: [
                ("http://example.com/api", "http://EXAMPLE.com:80/other", true),
                ("https://example.com/api", "https://example.com:443/api", true),
                ("http://example.com/api", "https://example.com/api", true),
                ("http://example.com:80/api", "https://example.com:443/api", true),
                ("http://example.com:11434/api", "https://example.com/api", false),
                ("http://example.com/api", "https://example.com:8443/api", false),
                ("http://example.com/api", "https://www.example.com/api", false),
                ("https://example.com/api", "http://example.com/api", false),
                ("http://example.com/api", "http://example.org/api", false),
                ("http://example.com/api", "http://example.com.example.org/api", false),
                ("http://example.com/api", "file:///api", false),
            ])
        func addresses(origin: String, target: String, follows: Bool) throws {
            var request = URLRequest(url: try #require(URL(string: target)))
            request.httpMethod = "POST"
            request.setValue("fake-key", forHTTPHeaderField: "X-API-Key")
            let delegate = Client.TaskDelegate(headers: ["x-api-key": "fake-key"], host: Client.defaultHost)
            let url = URL(string: origin)
            #expect(Client.TaskDelegate.canFollow(request, from: url) == follows)

            // A key stays at its origin, also if the address changes only from HTTP to HTTPS.
            let isSameOrigin = target.contains("/other") || origin.hasPrefix("https:") && follows
            #expect(
                delegate.prepare(request, from: url).value(forHTTPHeaderField: "X-API-Key")
                    == (isSameOrigin ? "fake-key" : nil))

            request.httpMethod = "GET"
            #expect(Client.TaskDelegate.canFollow(request, from: url))
        }
    }
#endif
