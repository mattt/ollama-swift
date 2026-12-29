#if canImport(Network)
    import Foundation
    import Network
    import Testing

    @testable import Ollama

    /// A client without a `session` argument creates its own session.
    /// A `URLProtocol` cannot answer the requests of that session, so these tests use a TCP server.
    @Suite(.timeLimit(.minutes(1)))
    struct ReleasedClientTests {
        @Test("The connections of a client close after its release")
        func closesConnections() async throws {
            let server = try await TCPServer()
            defer { server.stop() }
            var client: Client? = Client(host: server.host)
            #expect(try await client?.version().version == "0.40.26")
            client = nil

            // A connection that no one closes stays open for 30 seconds.
            let start = ContinuousClock.now
            for await _ in server.closedConnections { break }
            #expect(ContinuousClock.now - start < .seconds(10))
        }

        @Test("A stream continues after the release of its client")
        func finishesStream() async throws {
            let server = try await TCPServer()
            defer { server.stop() }
            let stream = Client(host: server.host).pullModelStream("llama3.2")

            let states = try await stream.map(\.status).reduce(into: []) { $0.append($1) }
            #expect(states == ["pulling manifest", "success"])
        }
    }

    /// A server on a free port of this computer.
    ///
    /// It answers a `GET` request with a version, and each other request with a slow stream.
    private final class TCPServer: Sendable {
        let host: URL
        /// An element for each connection that the client closed.
        let closedConnections: AsyncStream<Void>
        private let listener: NWListener

        init() async throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let listener = try NWListener(using: parameters)
            let (closedConnections, closed) = AsyncStream.makeStream(of: Void.self)
            let (states, state) = AsyncStream.makeStream(of: NWListener.State.self)
            let queue = DispatchQueue(label: "TCPServer")

            listener.stateUpdateHandler = { state.yield($0) }
            listener.newConnectionHandler = { connection in
                connection.start(queue: queue)
                Self.receive(from: connection, on: queue) { closed.yield() }
            }
            listener.start(queue: queue)
            for await state in states {
                if case .ready = state { break }
                if case .failed(let error) = state { throw error }
            }

            self.host = URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!
            self.closedConnections = closedConnections
            self.listener = listener
        }

        func stop() {
            listener.cancel()
        }

        private static func receive(
            from connection: NWConnection, after previous: Data = Data(), on queue: DispatchQueue,
            closed: @escaping @Sendable () -> Void
        ) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                // One read can contain a part of the header.
                var received = previous + (data ?? Data())
                if received.range(of: Data("\r\n\r\n".utf8)) == nil {
                    // The rest of the header, or the body of the request, comes later.
                } else if received.starts(with: Data("GET".utf8)) {
                    let body = #"{"version":"0.40.26"}"#
                    send("HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)", to: connection)
                    received = Data()
                } else if received.starts(with: Data("POST".utf8)) {
                    send(
                        "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n" + #"{"status":"pulling manifest"}"# + "\n",
                        to: connection)
                    queue.asyncAfter(deadline: .now() + .milliseconds(200)) {
                        send(#"{"status":"success"}"# + "\n", to: connection, isLast: true)
                    }
                    received = Data()
                }
                if isComplete || error != nil {
                    closed()
                    connection.cancel()
                } else {
                    receive(from: connection, after: received, on: queue, closed: closed)
                }
            }
        }

        private static func send(_ text: String, to connection: NWConnection, isLast: Bool = false) {
            connection.send(
                content: Data(text.utf8),
                completion: .contentProcessed { _ in
                    if isLast { connection.cancel() }
                })
        }
    }
#endif
