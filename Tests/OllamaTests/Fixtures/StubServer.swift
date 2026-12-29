import Foundation
import Testing

@testable import Ollama

/// A server that answers from memory and records the requests that it receives.
///
/// Each stub has its own host name, so tests can run at the same time.
final class StubServer: @unchecked Sendable {
    /// A request that the server received.
    struct Request {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data

        var path: String { url.path }

        /// The body, decoded from JSON.
        var json: [String: Any] {
            (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        }

        /// The body as text, which shows the order of the keys.
        var text: String { String(decoding: body, as: UTF8.self) }
    }

    /// A response that the server sends.
    struct Response: Sendable {
        var status = 200
        var headers = ["Content-Type": "application/json"]
        var chunks: [Data] = []
        var failure: URLError?

        /// Whether the connection stays open after the last chunk.
        var staysOpen = false

        static func json(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> Response {
            Response(
                status: status,
                headers: ["Content-Type": "application/json"].merging(headers) { $1 },
                chunks: [Data(text.utf8)])
        }

        /// A stream of newline-delimited JSON.
        static func lines(_ lines: [String], staysOpen: Bool = false) -> Response {
            Response(
                headers: ["Content-Type": "application/x-ndjson"],
                chunks: lines.map { Data(($0 + "\n").utf8) },
                staysOpen: staysOpen)
        }
    }

    let host: URL
    private let session: URLSession
    private let respond: @Sendable (Request) -> Response
    private let lock = NSLock()
    private var received: [Request] = []
    private var stopped = 0

    init(respond: @escaping @Sendable (Request) -> Response) {
        self.host = URL(string: "http://\(UUID().uuidString.lowercased()).invalid")!
        self.respond = respond
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        self.session = URLSession(configuration: configuration)
        StubProtocol.register(self)
    }

    convenience init(_ response: Response) {
        self.init { _ in response }
    }

    /// Creates a client that sends its requests to this server.
    func client(
        path: String = "", userAgent: String? = nil, headers: [String: String] = [:],
        sessionHeaders: [String: String] = [:]
    ) -> Client {
        let configuration = session.configuration
        configuration.httpAdditionalHeaders = sessionHeaders
        let session = sessionHeaders.isEmpty ? session : URLSession(configuration: configuration)
        return Client(
            session: session, host: URL(string: host.absoluteString + path)!, userAgent: userAgent,
            headers: headers)
    }

    /// The requests that the server received, oldest first.
    var requests: [Request] { lock.withLock { received } }

    /// The only request that the server received.
    func request() throws -> Request {
        let requests = requests
        try #require(requests.count == 1)
        return requests[0]
    }

    /// The number of connections that the client closed or that finished.
    var stoppedCount: Int { lock.withLock { stopped } }

    fileprivate func receive(_ request: Request) -> Response {
        lock.withLock { received.append(request) }
        return respond(request)
    }

    fileprivate func stop() {
        lock.withLock { stopped += 1 }
    }
}

private final class StubProtocol: URLProtocol, @unchecked Sendable {
    /// The servers stay in memory, so a test can use a client without a reference to its server.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var servers: [String: StubServer] = [:]

    static func register(_ server: StubServer) {
        lock.withLock { servers[server.host.host!] = server }
    }

    private var server: StubServer? {
        Self.lock.withLock { Self.servers[request.url?.host ?? ""] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let server, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let response = server.receive(
            StubServer.Request(
                method: request.httpMethod ?? "",
                url: url,
                headers: request.allHTTPHeaderFields ?? [:],
                body: request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()))
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(
                url: url, statusCode: response.status, httpVersion: "HTTP/1.1",
                headerFields: response.headers)!,
            cacheStoragePolicy: .notAllowed)
        for chunk in response.chunks {
            client?.urlProtocol(self, didLoad: chunk)
        }
        if let failure = response.failure {
            client?.urlProtocol(self, didFailWithError: failure)
        } else if !response.staysOpen {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        server?.stop()
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(buffer, count: count)
        }
        return data
    }
}
