#if canImport(Network)
    import Foundation
    import Network

    /// An HTTP server on a free port of this computer, for tests that need a real connection.
    final class LocalServer: Sendable {
        struct Request: Sendable {
            var method = ""
            var path = ""
            /// The fields of the header, with names in lowercase.
            var headers: [String: String] = [:]
            var body = ""
        }

        struct Response: Sendable {
            var status = 200
            var headers: [String: String] = [:]
            /// The parts of the body, which the server sends one after another.
            var chunks: [String] = []
        }

        let url: URL
        private let listener: NWListener
        private let log = Log()

        /// The requests that the server received, oldest first.
        var requests: [Request] { log.requests }

        /// Starts a server that closes each connection after the response.
        init(respond: @escaping @Sendable (Request) -> Response) async throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let listener = try NWListener(using: parameters)
            let queue = DispatchQueue(label: "LocalServer")
            let (states, continuation) = AsyncStream.makeStream(of: NWListener.State.self)

            listener.stateUpdateHandler = { continuation.yield($0) }
            listener.newConnectionHandler = { [log] connection in
                connection.start(queue: queue)
                Self.receive(from: connection) { request in
                    log.append(request)
                    Self.send(respond(request), to: connection)
                }
            }
            listener.start(queue: queue)
            for await state in states {
                if case .ready = state { break }
                if case .failed(let error) = state { throw error }
            }

            self.url = URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!
            self.listener = listener
        }

        func stop() {
            listener.cancel()
        }

        private static func receive(
            from connection: NWConnection, after previous: Data = Data(),
            completion: @escaping @Sendable (Request) -> Void
        ) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                // One read can contain a part of the request.
                let received = previous + (data ?? Data())
                if let request = Request(received) {
                    completion(request)
                } else if isComplete || error != nil {
                    connection.cancel()
                } else {
                    receive(from: connection, after: received, completion: completion)
                }
            }
        }

        private static func send(_ response: Response, to connection: NWConnection) {
            var head = "HTTP/1.1 \(response.status) Status\r\nConnection: close\r\n"
            for (name, value) in response.headers { head += "\(name): \(value)\r\n" }
            let length = response.chunks.reduce(0) { $0 + $1.utf8.count }
            head += "Content-Length: \(length)\r\n\r\n"

            for chunk in [head] + response.chunks {
                connection.send(content: Data(chunk.utf8), completion: .contentProcessed { _ in })
            }
            connection.send(
                content: nil, contentContext: .finalMessage,
                completion: .contentProcessed { _ in connection.cancel() })
        }

        private final class Log: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [Request] = []

            var requests: [Request] { lock.withLock { storage } }

            func append(_ request: Request) {
                lock.withLock { storage.append(request) }
            }
        }
    }

    extension LocalServer.Request {
        /// Reads a request, or returns `nil` if the data does not contain all of it.
        fileprivate init?(_ data: Data) {
            guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }

            let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let words = lines[0].split(separator: " ")
            for line in lines.dropFirst() {
                let field = line.split(separator: ":", maxSplits: 1)
                headers[field[0].lowercased()] = field[1].trimmingCharacters(in: .whitespaces)
            }

            let content = data[end.upperBound...]
            guard content.count >= headers["content-length"].flatMap(Int.init) ?? 0 else { return nil }
            (method, path) = (String(words[0]), String(words[1]))
            body = String(decoding: content, as: UTF8.self)
        }
    }
#endif
