import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// An Ollama HTTP API client.
///
/// This client provides methods to interact with the Ollama API,
/// allowing you to generate text, chat, create embeddings, answer decision questions, and manage models.
///
/// A client is safe to use from any task or actor.
/// Requests are encoded and responses are decoded outside the main actor.
///
/// If a server redirects a request to another origin, which is a different scheme, host, or port,
/// the client does not send its ``headers`` or the body of a request there.
/// It thus does not follow a redirect that keeps the method and the body,
/// such as one with the status 307 or 308,
/// unless the redirect only changes `http` to `https` and both addresses have the default ports.
/// A copy, a deletion, and an upload follow a redirect only if it keeps the method and the endpoint,
/// such as `/api/delete`. The part of the path before the endpoint can change.
/// `URLSession` removes the header `Authorization` after each redirect.
///
/// - SeeAlso: [Ollama API Documentation](https://docs.ollama.com/api)
public final class Client: Sendable {
    /// The default host URL for the Ollama API.
    public static let defaultHost = URL(string: "http://localhost:11434")!

    /// A default client instance using the default host.
    public static let `default` = Client(host: defaultHost)

    /// The host URL for requests made by the client.
    ///
    /// The client appends the path of each endpoint to the path of this URL,
    /// so a server behind a reverse proxy can have a base path,
    /// such as `https://example.com/ollama/`.
    public let host: URL

    /// The value for the `User-Agent` header sent in requests, if any.
    public let userAgent: String?

    /// Additional headers sent in requests, by name.
    ///
    /// The text of an error does not repeat a key in these headers, see ``Error``.
    ///
    /// For a model with a cloud name, such as `gemma4:cloud`,
    /// an Ollama server forwards these headers to `ollama.com`,
    /// except for `Authorization`, which it replaces.
    public let headers: [String: String]

    /// The underlying client session.
    ///
    /// Requests skip the URL cache of the session.
    let session: URLSession

    /// The delegate of each task of the session.
    private let taskDelegate: TaskDelegate

    /// Whether the client created the session.
    private let ownsSession: Bool

    /// Creates a client with the specified session, host, user agent, and headers.
    ///
    /// To send requests directly to Ollama's cloud,
    /// use the host `https://ollama.com` and an [API key](https://ollama.com/settings/keys):
    ///
    /// ```swift
    /// let client = Client(
    ///     host: URL(string: "https://ollama.com")!,
    ///     headers: ["Authorization": "Bearer \(apiKey)"]
    /// )
    /// ```
    ///
    /// - Parameters:
    ///   - session: The underlying client session.
    ///     If you do not provide one, the client creates a session that waits up to one hour for data,
    ///     because the server sends nothing while it loads a model
    ///     or generates a response that is not streamed.
    ///     `URLSession` sends the `httpAdditionalHeaders` of a session to each address, also after a redirect,
    ///     so use `headers` for a key.
    ///   - host: The host URL to use for requests. Do not include `/api`.
    ///   - userAgent: The value for the `User-Agent` header sent in requests, if any. Defaults to `nil`.
    ///   - headers: Additional headers to send in requests, by name. These replace the client's own headers,
    ///     but the client adds `no-store` to `Cache-Control`, and it sets the `Content-Type` of an uploaded file.
    ///     If a value contains a line break, or a character that is not in Latin-1, each request throws an error.
    public init(
        session: URLSession? = nil,
        host: URL,
        userAgent: String? = nil,
        headers: [String: String] = [:]
    ) {
        var host = host
        if !host.path.hasSuffix("/") {
            host = host.appendingPathComponent("")
        }

        self.host = host
        self.userAgent = userAgent
        self.headers = headers
        self.taskDelegate = TaskDelegate(headers: headers, host: host)
        self.ownsSession = session == nil
        self.session = session ?? {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 60 * 60
            // By default, a seventh request to a host waits until one of the others is complete,
            // and a stream or a download of a model can take a long time.
            configuration.httpMaximumConnectionsPerHost = 100
            configuration.urlCache = nil
            return URLSession(configuration: configuration)
        }()
    }

    deinit {
        // A session keeps its connections open until it is invalidated.
        // A request or a stream that is not complete keeps the client in memory.
        if ownsSession {
            session.finishTasksAndInvalidate()
        }
    }

    enum Method: String, Hashable {
        case get = "GET"
        case head = "HEAD"
        case post = "POST"
        case delete = "DELETE"
    }

    /// Sends a request and returns the body of the response.
    ///
    /// - Throws: A ``Error/Code/serverError`` if the status is not in the range 200–299.
    @discardableResult
    func send(
        _ method: Method,
        _ path: String,
        params: Value.Object? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        try await send(createRequest(method, path, params: params))
    }

    /// Sends a request and returns the body of the response.
    ///
    /// - Parameters:
    ///   - request: The request to send.
    ///   - load: The function of the session that sends the request.
    /// - Throws: A ``Error/Code/serverError`` if the status is not in the range 200–299,
    ///   or if the body is an error object,
    ///   or a `CancellationError` if the task is cancelled.
    @discardableResult
    func send(
        _ request: URLRequest,
        load: (URLSession, URLRequest, any URLSessionTaskDelegate) async throws -> (Data, URLResponse) = {
            try await $0.data(for: $1, delegate: $2)
        }
    ) async throws -> (Data, HTTPURLResponse) {
        // A session can start a request before it finds that the task is cancelled.
        try Task.checkCancellation()

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await load(session, request, taskDelegate)
        } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
            throw CancellationError()
        }
        let httpResponse = try validateResponse(response)

        guard (200..<300).contains(httpResponse.statusCode) else {
            throw redacted(Error(body: data, response: httpResponse))
        }
        // The server can find an error after it sent the status 200.
        if let error = Error(errorObject: data, response: httpResponse) {
            throw redacted(error)
        }
        return (data, httpResponse)
    }

    /// Sends a request and decodes the body of the response.
    func fetch<T: Decodable>(
        _ method: Method,
        _ path: String,
        params: Value.Object? = nil
    ) async throws -> T {
        let (data, response) = try await send(method, path, params: params)
        guard !data.isEmpty else {
            var error = Error(.invalidResponse, message: "The response has no body.")
            error.response = response
            throw error
        }
        return try decode(T.self, from: data, response: response)
    }

    /// Decodes a complete response, or one object from a stream.
    private func decode<T: Decodable>(
        _ type: T.Type, from data: Data, response: HTTPURLResponse
    ) throws -> T {
        do {
            let decoder = JSONDecoder()
            decoder.userInfo[JSONKeyOrder.userInfoKey] = JSONKeyOrder(data)
            return try decoder.decode(type, from: data)
        } catch {
            throw redacted(Error(decodingError: error, response: response))
        }
    }

    /// Removes the keys of the client and of its session from the text of an error,
    /// because a server can repeat a header in its response.
    private func redacted(_ error: Error) -> Error {
        var sessionHeaders: [String: String] = [:]
        for case let (name as String, value as String) in session.configuration.httpAdditionalHeaders ?? [:] {
            sessionHeaders[name] = value
        }
        return error.redacting(Self.secrets(in: headers) + Self.secrets(in: sessionHeaders))
    }

    /// Sends a request and decodes each line of the response as one object.
    ///
    /// If the task that reads the stream is cancelled, the stream throws a `CancellationError`.
    ///
    /// - Parameters:
    ///   - params: The body of the request. If this throws an error, the stream throws it.
    ///   - isLast: Whether an object is the last one of a complete stream.
    ///     If the stream ends after a different object, the stream throws an error.
    func fetchStream<T: Decodable & Sendable>(
        _ method: Method,
        _ path: String,
        params: @autoclosure @escaping @Sendable () throws -> Value.Object,
        isLast: @escaping @Sendable (T) -> Bool
    ) -> ResponseStream<T> {
        // The task that sends the request is not a child of the current task,
        // so a cancellation of the current task does not stop it.
        guard !Task.isCancelled else {
            return ResponseStream { $0.finish(throwing: CancellationError()) }
        }
        return ResponseStream { continuation in
            let task = Task {
                do {
                    let request = try createRequest(method, path, params: params())
                    try Task.checkCancellation()
                    let (bytes, response) = try await session.bytes(for: request, delegate: taskDelegate)
                    let httpResponse = try validateResponse(response)

                    guard (200..<300).contains(httpResponse.statusCode) else {
                        var body = Data()
                        for try await byte in bytes.prefix(Self.maximumErrorLength) {
                            body.append(byte)
                        }
                        throw redacted(Error(body: body, response: httpResponse))
                    }

                    var isComplete = false
                    func yield(_ line: Data) throws {
                        // An error can come with the fields of a normal object.
                        if let error = Error(errorObject: line, response: httpResponse) {
                            throw redacted(error)
                        }
                        let object = try decode(T.self, from: line, response: httpResponse)
                        isComplete = isLast(object)
                        continuation.yield(object)
                    }

                    // Each line is one JSON object.
                    var line = Data()
                    for try await byte in bytes {
                        if byte != UInt8(ascii: "\n") {
                            line.append(byte)
                        } else if !line.isEmpty {
                            try yield(line)
                            line.removeAll(keepingCapacity: true)
                        }
                    }
                    var cause: Swift.Error?
                    if !line.isEmpty {
                        do {
                            try yield(line)
                        } catch let error as Error
                            where error.code == .decodingFailed && !Self.isJSON(line)
                        {
                            // The connection closed in the middle of the line.
                            isComplete = false
                            cause = error.underlyingError
                        }
                    }

                    guard isComplete else {
                        var error = Error(
                            .incompleteStream,
                            message: "The stream ended before the server finished the response.")
                        error.response = httpResponse
                        error.underlyingError = cause
                        throw error
                    }

                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                // When the consumer's task is cancelled, a stream ends without an error by default,
                // so a partial response would look like a complete one.
                // This has no effect if the stream ended before.
                continuation.finish(throwing: CancellationError())
                task.cancel()
            }
        }
    }

    /// The maximum number of bytes that a stream reads from a response with an error status.
    private static let maximumErrorLength = 1 << 20

    private static func isJSON(_ data: Data) -> Bool {
        (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) != nil
    }

    func createRequest(
        _ method: Method,
        _ path: String,
        params: Value.Object? = nil
    ) throws -> URLRequest {
        // `URLSession` drops a value with a line break, and it cuts a value at a character
        // that is not in Latin-1. It does not report an error.
        // For example, an API key from a file can end with a line break or start with a byte order mark.
        let values = headers.merging(["User-Agent": userAgent ?? ""]) { value, _ in value }
        for (name, value) in values
        where value.contains(where: \.isNewline) || value.unicodeScalars.contains(where: { $0.value > 0xFF })
        {
            throw Error(
                .invalidRequest,
                message: "The value of the header \(name) contains a line break or a character outside Latin-1.")
        }
        let httpBody = try params.map { try Value.object($0).jsonData }

        var request = URLRequest(url: host.appending(path: path))
        request.httpMethod = method.rawValue

        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let httpBody {
            request.httpBody = httpBody
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.skipCache()

        return request
    }

    private func validateResponse(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw Error(.invalidResponse, message: "The response is not an HTTP response.")
        }
        return httpResponse
    }
}

// MARK: - Generated Tokens

extension Client {
    /// The reason that a model stopped.
    ///
    /// A cloud model can give a reason that has no constant.
    public struct DoneReason: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
        public let rawValue: String

        public init(rawValue: String) {
            self.rawValue = rawValue
        }

        public var description: String { rawValue }

        /// The model completed its response.
        public static let stop = DoneReason(rawValue: "stop")

        /// The response has the maximum number of tokens.
        public static let length = DoneReason(rawValue: "length")

        /// The request loaded the model, because it had no prompt or messages.
        public static let load = DoneReason(rawValue: "load")

        /// The request unloaded the model.
        public static let unload = DoneReason(rawValue: "unload")
    }

    /// The log probability of a generated token.
    public struct Logprob: Hashable, Codable, Sendable {
        /// A token that the model could generate at the same position.
        public struct Candidate: Hashable, Codable, Sendable {
            /// The text of the token.
            public var token: String

            /// The natural logarithm of the probability of the token.
            public var logprob: Double

            /// The UTF-8 bytes of the token.
            ///
            /// A token can be a part of a character, so its text can be incomplete.
            public var bytes: [UInt8]?

            /// Creates a candidate.
            ///
            /// - Parameters:
            ///   - token: The text of the token.
            ///   - logprob: The natural logarithm of the probability of the token.
            public init(token: String, logprob: Double) {
                self.token = token
                self.logprob = logprob
            }
        }

        /// The text of the token.
        public var token: String

        /// The natural logarithm of the probability of the token.
        public var logprob: Double

        /// The UTF-8 bytes of the token.
        ///
        /// A token can be a part of a character, so its text can be incomplete.
        public var bytes: [UInt8]?

        /// The most probable tokens at this position, if the request asks for them.
        public var topLogprobs: [Candidate]?

        private enum CodingKeys: String, CodingKey {
            case token
            case logprob
            case bytes
            case topLogprobs = "top_logprobs"
        }

        /// Creates a log probability.
        ///
        /// - Parameters:
        ///   - token: The text of the token.
        ///   - logprob: The natural logarithm of the probability of the token.
        public init(token: String, logprob: Double) {
            self.token = token
            self.logprob = logprob
        }
    }
}

// MARK: - Generate

extension Client {
    /// Represents a response to a prompt from the model.
    public struct GenerateResponse: Hashable, Codable, Sendable {
        /// The model used for generation.
        public var model: Model.ID
        /// The name of the model on the remote host, if another server runs the model.
        public var remoteModel: String?
        /// The URL of the host that runs the model, if another server runs it.
        public var remoteHost: String?
        /// The date and time the response was created.
        public var createdAt: Date
        /// The generated text, or the next part of it in a stream.
        public var response: String
        /// Whether the generation is complete.
        public var done: Bool
        /// The reason that the generation is complete, if reported by the server.
        public var doneReason: DoneReason?
        /// The context of the generation, for use in the next request.
        ///
        /// Ollama has deprecated the context. Use ``Client/chat(_:)`` for a conversation.
        public var context: [Int]?
        /// The thinking process of the model.
        public var thinking: String?
        /// The functions that the model asks you to call.
        ///
        /// Only some models give these for a prompt. Use ``Client/chat(_:)`` to provide tools.
        public var toolCalls: [Chat.Message.ToolCall]?
        /// The log probabilities of the generated tokens, if the request asks for them.
        public var logprobs: [Logprob]?

        /// The total duration of the generation.
        public var totalDuration: Duration?
        /// The time to load the model.
        public var loadDuration: Duration?
        /// The number of tokens in the prompt.
        public var promptEvalCount: Int?
        /// The number of prompt tokens read from the cache, if reported by the server.
        public var promptEvalCachedCount: Int?
        /// The time to evaluate the prompt.
        public var promptEvalDuration: Duration?
        /// The number of generated tokens.
        public var evalCount: Int?
        /// The time to generate the tokens.
        public var evalDuration: Duration?

        private enum CodingKeys: String, CodingKey {
            case model
            case remoteModel = "remote_model"
            case remoteHost = "remote_host"
            case createdAt = "created_at"
            case response
            case done
            case doneReason = "done_reason"
            case context
            case thinking
            case toolCalls = "tool_calls"
            case logprobs
            case totalDuration = "total_duration"
            case loadDuration = "load_duration"
            case promptEvalCount = "prompt_eval_count"
            case promptEvalCachedCount = "prompt_eval_cached_count"
            case promptEvalDuration = "prompt_eval_duration"
            case evalCount = "eval_count"
            case evalDuration = "eval_duration"
        }

        /// Creates a generate response object.
        ///
        /// Set the other properties after you create the object.
        ///
        /// - Parameters:
        ///   - model: The model used for generation.
        ///   - createdAt: The date and time the response was created.
        ///   - response: The generated text response.
        ///   - done: Whether the generation is complete.
        ///   - context: The context of the generation.
        ///   - thinking: The thinking of the generation.
        ///   - totalDuration: The total duration of the generation.
        ///   - loadDuration: The load duration of the generation.
        ///   - promptEvalCount: The prompt evaluation count of the generation.
        ///   - promptEvalDuration: The prompt evaluation duration of the generation.
        ///   - evalCount: The evaluation count of the generation.
        ///   - evalDuration: The evaluation duration of the generation.
        public init(
            model: Model.ID,
            createdAt: Date,
            response: String,
            done: Bool,
            context: [Int]? = nil,
            thinking: String? = nil,
            totalDuration: Duration? = nil,
            loadDuration: Duration? = nil,
            promptEvalCount: Int? = nil,
            promptEvalDuration: Duration? = nil,
            evalCount: Int? = nil,
            evalDuration: Duration? = nil
        ) {
            self.model = model
            self.createdAt = createdAt
            self.response = response
            self.done = done
            self.context = context
            self.thinking = thinking
            self.totalDuration = totalDuration
            self.loadDuration = loadDuration
            self.promptEvalCount = promptEvalCount
            self.promptEvalDuration = promptEvalDuration
            self.evalCount = evalCount
            self.evalDuration = evalDuration
        }
    }

    /// A request for a response to a prompt.
    ///
    /// ```swift
    /// var request = Client.GenerateRequest(model: "qwen2.5-coder:1.5b", prompt: "def add(")
    /// request.suffix = "return c"
    /// let response = try await client.generate(request)
    /// ```
    public struct GenerateRequest: Hashable, Sendable {
        /// The name of the model to use for generation.
        public var model: Model.ID

        /// The prompt to generate a response for.
        ///
        /// If the prompt is empty, the server loads the model and generates nothing.
        public var prompt: String

        /// The text after the response, for a model that can insert text.
        ///
        /// Requires a model with the ``Model/Capability/insert`` capability.
        public var suffix: String?

        /// The images for a multimodal model.
        ///
        /// Models that support audio also accept WAV data.
        public var images: [Data]?

        /// The format of the response: `"json"`, or a JSON schema for the response.
        public var format: Value?

        /// Additional model parameters, such as `temperature`.
        public var options: [String: Value]?

        /// The system message, which overrides the one of the model.
        public var system: String?

        /// The prompt template, which overrides the one of the model.
        public var template: String?

        /// The context from a previous response.
        ///
        /// Ollama has deprecated the context. Use ``Client/chat(_:)`` for a conversation.
        public var context: [Int]?

        /// Whether the server gives the prompt to the model without formatting.
        ///
        /// If the value is `true`, the server gives an error for a request
        /// that has ``system``, ``template``, or ``context``.
        public var raw = false

        /// Whether the model thinks before it responds, or a level of thinking.
        ///
        /// If the value is `nil`, the server uses the default of the model.
        public var think: Think?

        /// How long the model stays in memory after the request.
        public var keepAlive: KeepAlive = .default

        /// Whether the server removes a part of a prompt that is longer than the context length.
        ///
        /// If the value is `false`, the server can give an error for such a prompt.
        /// If the value is `nil`, the server uses its default, which is `true`.
        ///
        /// The value has no effect for a model in the safetensors format.
        /// For such a model, the server gives an error for a prompt that is too long.
        public var truncate: Bool?

        /// Whether the server removes the start of the context when the response fills it.
        ///
        /// If the value is `false`, the response stops with the reason ``DoneReason/length``,
        /// and the server gives an error for a prompt that fills the context.
        /// If the value is `nil`, the server uses the default of the model.
        /// Some models, such as the ones with vision, cannot do this.
        public var shift: Bool?

        /// Whether the response includes the log probability of each generated token.
        public var logprobs = false

        /// The number of the most probable tokens to include for each position, from 0 to 20.
        ///
        /// The server uses this value only if ``logprobs`` is `true`.
        public var topLogprobs: Int?

        /// Creates a request.
        ///
        /// Set the other properties after you create the request.
        ///
        /// - Parameters:
        ///   - model: The name of the model to use for generation.
        ///   - prompt: The prompt to generate a response for.
        public init(model: Model.ID, prompt: String) {
            self.model = model
            self.prompt = prompt
        }

        fileprivate func params(stream: Bool) -> Value.Object {
            var params: Value.Object = [
                "model": .string(model.rawValue),
                "prompt": .string(prompt),
                "stream": .bool(stream),
                "raw": .bool(raw),
            ]
            params["suffix"] = suffix.map { .string($0) }
            params["images"] = images.map(Value.images)
            params["format"] = format
            params["options"] = options.map { .object(Value.Object($0)) }
            params["system"] = system.map { .string($0) }
            params["template"] = template.map { .string($0) }
            params["context"] = context.map { .array($0.map { .int($0) }) }
            params["think"] = think?.requestValue
            params["keep_alive"] = keepAlive.value
            params["truncate"] = truncate.map { .bool($0) }
            params["shift"] = shift.map { .bool($0) }
            params["logprobs"] = logprobs ? true : nil
            params["top_logprobs"] = topLogprobs.map { .int($0) }
            return params
        }
    }

    /// Generates a response to a prompt.
    ///
    /// - Parameter request: The request.
    /// - Returns: A `GenerateResponse` containing the generated text and additional information.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func generate(_ request: GenerateRequest) async throws -> GenerateResponse {
        try await fetch(.post, "/api/generate", params: request.params(stream: false))
    }

    /// Generates a streaming response to a prompt.
    ///
    /// - Parameter request: The request.
    /// - Returns: An async throwing stream of `GenerateResponse` objects containing generated text chunks and additional information.
    ///   The stream throws an error if the request fails, a response cannot be decoded, or your task is cancelled.
    ///
    /// - Note: The request starts immediately.
    ///   If you leave the loop before the last object, the client closes the connection, and the server stops.
    public func generateStream(
        _ request: GenerateRequest
    ) -> ResponseStream<GenerateResponse> {
        fetchStream(.post, "/api/generate", params: request.params(stream: true)) { $0.done }
    }

    /// Generates a response for a given prompt with a provided model.
    ///
    /// For more controls, use ``generate(_:)``.
    ///
    /// - Parameters:
    ///   - model: The name of the model to use for generation.
    ///   - prompt: The prompt to generate a response for.
    ///   - images: Optional list of image data (for multimodal models).
    ///   - format: Optional format specification. Can be either a string ("json") or a JSON schema to constrain the model's output.
    ///   - options: Additional model parameters as specified in the Modelfile documentation.
    ///   - system: System message to override what is defined in the Modelfile.
    ///   - template: The prompt template to use (overrides what is defined in the Modelfile).
    ///   - context: The context parameter returned from a previous request to keep a short conversational memory.
    ///   - raw: If true, no formatting will be applied to the prompt. The server gives an error if you also set `system`, `template`, or `context`.
    ///   - think: Whether the model thinks before it responds, or a level of thinking. Requires thinking support from the model. Defaults to `nil`, which uses the default of the model.
    ///   - keepAlive: Controls how long the model will stay loaded into memory following the request. Defaults to `.default` which uses the server's default (typically 5 minutes).
    /// - Returns: A `GenerateResponse` containing the generated text and additional information.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func generate(
        model: Model.ID,
        prompt: String,
        images: [Data]? = nil,
        format: Value? = nil,
        options: [String: Value]? = nil,
        system: String? = nil,
        template: String? = nil,
        context: [Int]? = nil,
        raw: Bool = false,
        think: Think? = nil,
        keepAlive: KeepAlive = .default
    ) async throws -> GenerateResponse {
        var request = GenerateRequest(model: model, prompt: prompt)
        request.images = images
        request.format = format
        request.options = options
        request.system = system
        request.template = template
        request.context = context
        request.raw = raw
        request.think = think
        request.keepAlive = keepAlive
        return try await generate(request)
    }

    /// Generates a streaming response for a given prompt with a provided model.
    ///
    /// For more controls, use ``generateStream(_:)``.
    ///
    /// - Parameters:
    ///   - model: The name of the model to use for generation.
    ///   - prompt: The prompt to generate a response for.
    ///   - images: Optional list of image data (for multimodal models).
    ///   - format: Optional format specification. Can be either a string ("json") or a JSON schema to constrain the model's output.
    ///   - options: Additional model parameters as specified in the Modelfile documentation.
    ///   - system: System message to override what is defined in the Modelfile.
    ///   - template: The prompt template to use (overrides what is defined in the Modelfile).
    ///   - context: The context parameter returned from a previous request to keep a short conversational memory.
    ///   - raw: If true, no formatting will be applied to the prompt. The server gives an error if you also set `system`, `template`, or `context`.
    ///   - think: Whether the model thinks before it responds, or a level of thinking. Requires thinking support from the model. Defaults to `nil`, which uses the default of the model.
    ///   - keepAlive: Controls how long the model will stay loaded into memory following the request. Defaults to `.default` which uses the server's default (typically 5 minutes).
    /// - Returns: An async throwing stream of `GenerateResponse` objects containing generated text chunks and additional information.
    ///   The stream throws an error if the request fails, a response cannot be decoded, or your task is cancelled.
    ///
    /// - Note: The request starts immediately.
    ///   If you leave the loop before the last object, the client closes the connection, and the server stops.
    public func generateStream(
        model: Model.ID,
        prompt: String,
        images: [Data]? = nil,
        format: Value? = nil,
        options: [String: Value]? = nil,
        system: String? = nil,
        template: String? = nil,
        context: [Int]? = nil,
        raw: Bool = false,
        think: Think? = nil,
        keepAlive: KeepAlive = .default
    ) -> ResponseStream<GenerateResponse> {
        var request = GenerateRequest(model: model, prompt: prompt)
        request.images = images
        request.format = format
        request.options = options
        request.system = system
        request.template = template
        request.context = context
        request.raw = raw
        request.think = think
        request.keepAlive = keepAlive
        return generateStream(request)
    }
}

// MARK: - Chat

extension Client {
    /// Represents a chat response from the model.
    public struct ChatResponse: Hashable, Codable, Sendable {
        /// The model used for the chat.
        public var model: Model.ID
        /// The name of the model on the remote host, if another server runs the model.
        public var remoteModel: String?
        /// The URL of the host that runs the model, if another server runs it.
        public var remoteHost: String?
        /// The date and time the response was created.
        public var createdAt: Date
        /// The message of the chat, or the next part of it in a stream.
        public var message: Chat.Message
        /// Whether the chat is complete.
        public var done: Bool
        /// The reason that the chat is complete, if reported by the server.
        public var doneReason: DoneReason?
        /// The log probabilities of the generated tokens, if the request asks for them.
        public var logprobs: [Logprob]?

        /// The total duration of the chat.
        public var totalDuration: Duration?
        /// The time to load the model.
        public var loadDuration: Duration?
        /// The number of tokens in the prompt.
        public var promptEvalCount: Int?
        /// The number of prompt tokens read from the cache, if reported by the server.
        public var promptEvalCachedCount: Int?
        /// The time to evaluate the prompt.
        public var promptEvalDuration: Duration?
        /// The number of generated tokens.
        public var evalCount: Int?
        /// The time to generate the tokens.
        public var evalDuration: Duration?

        private enum CodingKeys: String, CodingKey {
            case model
            case remoteModel = "remote_model"
            case remoteHost = "remote_host"
            case createdAt = "created_at"
            case message
            case done
            case doneReason = "done_reason"
            case logprobs
            case totalDuration = "total_duration"
            case loadDuration = "load_duration"
            case promptEvalCount = "prompt_eval_count"
            case promptEvalCachedCount = "prompt_eval_cached_count"
            case promptEvalDuration = "prompt_eval_duration"
            case evalCount = "eval_count"
            case evalDuration = "eval_duration"
        }

        /// Creates a chat response object.
        ///
        /// Set the other properties after you create the object.
        ///
        /// - Parameters:
        ///   - model: The model used for the chat.
        ///   - createdAt: The date and time the response was created.
        ///   - message: The message of the chat.
        ///   - done: Whether the chat is complete.
        ///   - totalDuration: The total duration of the chat.
        ///   - loadDuration: The time to load the model.
        ///   - promptEvalCount: The number of tokens in the prompt.
        ///   - promptEvalDuration: The time to evaluate the prompt.
        ///   - evalCount: The number of generated tokens.
        ///   - evalDuration: The time to generate the tokens.
        public init(
            model: Model.ID,
            createdAt: Date,
            message: Chat.Message,
            done: Bool,
            totalDuration: Duration? = nil,
            loadDuration: Duration? = nil,
            promptEvalCount: Int? = nil,
            promptEvalDuration: Duration? = nil,
            evalCount: Int? = nil,
            evalDuration: Duration? = nil
        ) {
            self.model = model
            self.createdAt = createdAt
            self.message = message
            self.done = done
            self.totalDuration = totalDuration
            self.loadDuration = loadDuration
            self.promptEvalCount = promptEvalCount
            self.promptEvalDuration = promptEvalDuration
            self.evalCount = evalCount
            self.evalDuration = evalDuration
        }
    }

    /// A request for the next message in a chat.
    ///
    /// ```swift
    /// var request = Client.ChatRequest(model: "qwen3.5:4b", messages: [.user("Why is the sky blue?")])
    /// request.think = false
    /// request.logprobs = true
    /// let response = try await client.chat(request)
    /// ```
    public struct ChatRequest: Sendable {
        /// The name of the model to use for the chat.
        public var model: Model.ID

        /// The messages of the chat, used to keep a chat memory.
        ///
        /// If there are no messages, the server loads the model and generates nothing.
        public var messages: [Chat.Message]

        /// Additional model parameters, such as `temperature`.
        public var options: [String: Value]?

        /// The format of the response: `"json"`, or a JSON schema for the response.
        public var format: Value?

        /// The tools that the model can ask you to call.
        public var tools: [any ToolProtocol]?

        /// Whether the model thinks before it responds, or a level of thinking.
        ///
        /// If the value is `nil`, the server uses the default of the model.
        public var think: Think?

        /// How long the model stays in memory after the request.
        public var keepAlive: KeepAlive = .default

        /// Whether the server removes the oldest messages of a chat that is longer than the context length.
        ///
        /// If the value is `false`, the server can give an error for such a chat.
        /// If the value is `nil`, the server uses its default, which is `true`.
        ///
        /// The value has no effect for a model in the safetensors format.
        /// For such a model, the server gives an error for a chat that is too long.
        public var truncate: Bool?

        /// Whether the server removes the start of the context when the response fills it.
        ///
        /// If the value is `false`, the response stops with the reason ``DoneReason/length``,
        /// and the server gives an error for a prompt that fills the context.
        /// If the value is `nil`, the server uses the default of the model.
        /// Some models, such as the ones with vision, cannot do this.
        public var shift: Bool?

        /// Whether the response includes the log probability of each generated token.
        public var logprobs = false

        /// The number of the most probable tokens to include for each position, from 0 to 20.
        ///
        /// The server uses this value only if ``logprobs`` is `true`.
        public var topLogprobs: Int?

        /// Creates a request.
        ///
        /// Set the other properties after you create the request.
        ///
        /// - Parameters:
        ///   - model: The name of the model to use for the chat.
        ///   - messages: The messages of the chat, used to keep a chat memory.
        public init(model: Model.ID, messages: [Chat.Message]) {
            self.model = model
            self.messages = messages
        }

        fileprivate func params(stream: Bool) throws -> Value.Object {
            var params: Value.Object = [
                "model": .string(model.rawValue),
                "messages": .array(messages.map(\.value)),
                "stream": .bool(stream),
            ]
            params["options"] = options.map { .object(Value.Object($0)) }
            params["format"] = format
            params["tools"] = try tools.map { .array(try $0.map(Self.schema)) }
            params["think"] = think?.requestValue
            params["keep_alive"] = keepAlive.value
            params["truncate"] = truncate.map { .bool($0) }
            params["shift"] = shift.map { .bool($0) }
            params["logprobs"] = logprobs ? true : nil
            params["top_logprobs"] = topLogprobs.map { .int($0) }
            return params
        }

        private static func schema(of tool: any ToolProtocol) throws -> Value {
            do {
                return try Value(tool.schema)
            } catch {
                var requestError = Error(
                    .invalidRequest, message: "The client cannot encode the schema of a tool: \(error)")
                requestError.underlyingError = error
                throw requestError
            }
        }
    }

    /// Generates the next message in a chat.
    ///
    /// - Parameter request: The request.
    /// - Returns: A `ChatResponse` containing the generated message and additional information.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func chat(_ request: ChatRequest) async throws -> ChatResponse {
        try await fetch(.post, "/api/chat", params: try request.params(stream: false))
    }

    /// Generates a streaming chat response.
    ///
    /// - Parameter request: The request.
    /// - Returns: An async throwing stream of `ChatResponse` objects containing generated message chunks and additional information.
    ///   The stream throws an error if the request fails, a response cannot be decoded, or your task is cancelled.
    ///
    /// - Note: The request starts immediately.
    ///   If you leave the loop before the last object, the client closes the connection, and the server stops.
    public func chatStream(
        _ request: ChatRequest
    ) -> ResponseStream<ChatResponse> {
        fetchStream(.post, "/api/chat", params: try request.params(stream: true)) { $0.done }
    }

    /// Generates the next message in a chat with a provided model.
    ///
    /// For more controls, use ``chat(_:)``.
    ///
    /// - Parameters:
    ///   - model: The name of the model to use for the chat.
    ///   - messages: The messages of the chat, used to keep a chat memory.
    ///   - options: Additional model parameters as specified in the Modelfile documentation.
    ///   - format: Optional format specification. Can be either a string ("json") or a JSON schema to constrain the model's output.
    ///   - tools: Optional array of tools that can be called by the model.
    ///   - think: Whether the model thinks before it responds, or a level of thinking. Requires thinking support from the model. Defaults to `nil`, which uses the default of the model.
    ///   - keepAlive: Controls how long the model will stay loaded into memory following the request. Defaults to `.default` which uses the server's default (typically 5 minutes).
    /// - Returns: A `ChatResponse` containing the generated message and additional information.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func chat(
        model: Model.ID,
        messages: [Chat.Message],
        options: [String: Value]? = nil,
        format: Value? = nil,
        tools: [any ToolProtocol]? = nil,
        think: Think? = nil,
        keepAlive: KeepAlive = .default
    ) async throws -> ChatResponse {
        var request = ChatRequest(model: model, messages: messages)
        request.options = options
        request.format = format
        request.tools = tools
        request.think = think
        request.keepAlive = keepAlive
        return try await chat(request)
    }

    /// Generates a streaming chat response with a provided model.
    ///
    /// For more controls, use ``chatStream(_:)``.
    ///
    /// - Parameters:
    ///   - model: The name of the model to use for the chat.
    ///   - messages: The messages of the chat, used to keep a chat memory.
    ///   - options: Additional model parameters as specified in the Modelfile documentation.
    ///   - format: Optional format specification. Can be either a string ("json") or a JSON schema to constrain the model's output.
    ///   - tools: Optional array of tools that can be called by the model.
    ///   - think: Whether the model thinks before it responds, or a level of thinking. Requires thinking support from the model. Defaults to `nil`, which uses the default of the model.
    ///   - keepAlive: Controls how long the model will stay loaded into memory following the request. Defaults to `.default` which uses the server's default (typically 5 minutes).
    /// - Returns: An async throwing stream of `ChatResponse` objects containing generated message chunks and additional information.
    ///   The stream throws an error if the request fails, a response cannot be decoded, or your task is cancelled.
    ///
    /// - Note: The request starts immediately.
    ///   If you leave the loop before the last object, the client closes the connection, and the server stops.
    public func chatStream(
        model: Model.ID,
        messages: [Chat.Message],
        options: [String: Value]? = nil,
        format: Value? = nil,
        tools: [any ToolProtocol]? = nil,
        think: Think? = nil,
        keepAlive: KeepAlive = .default
    ) -> ResponseStream<ChatResponse> {
        var request = ChatRequest(model: model, messages: messages)
        request.options = options
        request.format = format
        request.tools = tools
        request.think = think
        request.keepAlive = keepAlive
        return chatStream(request)
    }
}

// MARK: - Embeddings

extension Client {
    /// Represents a response with embeddings from the model.
    public struct EmbedResponse: Hashable, Codable, Sendable {
        /// The model used to generate the embeddings.
        public var model: Model.ID
        /// One vector for each input, in the order of the inputs.
        public var embeddings: Embeddings
        /// The total duration of the request, if reported by the server.
        public var totalDuration: Duration?
        /// The time to load the model, if reported by the server.
        public var loadDuration: Duration?
        /// The number of tokens in the inputs, if reported by the server.
        public var promptEvalCount: Int?

        enum CodingKeys: String, CodingKey {
            case model
            case embeddings
            case totalDuration = "total_duration"
            case loadDuration = "load_duration"
            case promptEvalCount = "prompt_eval_count"
        }

        /// Creates an embed response object.
        ///
        /// Set the other properties after you create the object.
        ///
        /// - Parameters:
        ///   - model: The model used to generate the embeddings.
        ///   - embeddings: One vector for each input, in the order of the inputs.
        public init(model: Model.ID, embeddings: Embeddings) {
            self.model = model
            self.embeddings = embeddings
        }
    }

    /// A request for embeddings.
    ///
    /// ```swift
    /// var request = Client.EmbedRequest(model: "embeddinggemma", inputs: ["First", "Second"])
    /// request.dimensions = 256
    /// let response = try await client.embed(request)
    /// ```
    public struct EmbedRequest: Hashable, Sendable {
        /// One item to generate a vector for: text, an image, audio, or a combination of them.
        ///
        /// Most models accept only text. You can write a text input as a string literal.
        /// The server gives an error for an item with no content, so each initializer requires one.
        public struct Input: Hashable, Sendable, ExpressibleByStringInterpolation {
            /// The text of the item.
            public let text: String?

            /// The data of an image.
            public let image: Data?

            /// The data of an audio clip.
            public let audio: Data?

            /// Creates an input from text, which can have an image and audio.
            ///
            /// - Parameters:
            ///   - text: The text of the item.
            ///   - image: The data of an image.
            ///   - audio: The data of an audio clip.
            public init(text: String, image: Data? = nil, audio: Data? = nil) {
                self.text = text
                self.image = image
                self.audio = audio
            }

            /// Creates an input from an image, which can have audio.
            ///
            /// - Parameters:
            ///   - image: The data of an image.
            ///   - audio: The data of an audio clip.
            public init(image: Data, audio: Data? = nil) {
                self.text = nil
                self.image = image
                self.audio = audio
            }

            /// Creates an input from audio.
            ///
            /// - Parameter audio: The data of an audio clip.
            public init(audio: Data) {
                self.text = nil
                self.image = nil
                self.audio = audio
            }

            public init(stringLiteral value: String) {
                self.init(text: value)
            }

            fileprivate var value: Value {
                if let text, image == nil, audio == nil {
                    return .string(text)
                }
                var object: Value.Object = [:]
                object["text"] = text.map { .string($0) }
                object["image"] = image.map { .string($0.base64EncodedString()) }
                object["audio"] = audio.map { .string($0.base64EncodedString()) }
                return .object(object)
            }
        }

        /// The name of the model to use for generating embeddings.
        public var model: Model.ID

        /// The items to generate vectors for.
        ///
        /// If there are no items, the server loads the model and generates nothing.
        public var inputs: [Input]

        /// Whether the server removes the end of a text that is longer than the context length.
        ///
        /// If the value is `false`, the server gives an error for such a text.
        public var truncate = true

        /// The length of each vector, or `nil` for the length that the model generates.
        public var dimensions: Int?

        /// Additional model parameters, such as `num_ctx`.
        public var options: [String: Value]?

        /// How long the model stays in memory after the request.
        public var keepAlive: KeepAlive = .default

        /// Creates a request.
        ///
        /// Set the other properties after you create the request.
        ///
        /// - Parameters:
        ///   - model: The name of the model to use for generating embeddings.
        ///   - inputs: The items to generate vectors for.
        public init(model: Model.ID, inputs: [Input]) {
            self.model = model
            self.inputs = inputs
        }

        fileprivate var params: Value.Object {
            var params: Value.Object = [
                "model": .string(model.rawValue),
                "input": .array(inputs.map(\.value)),
                "truncate": .bool(truncate),
            ]
            params["dimensions"] = dimensions.map { .int($0) }
            params["options"] = options.map { .object(Value.Object($0)) }
            params["keep_alive"] = keepAlive.value
            return params
        }
    }

    /// Generates embeddings.
    ///
    /// - Parameter request: The request.
    /// - Returns: An `EmbedResponse` containing one vector for each input, and additional information.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func embed(_ request: EmbedRequest) async throws -> EmbedResponse {
        try await fetch(.post, "/api/embed", params: request.params)
    }

    /// Generates embeddings from a model for the given input.
    ///
    /// For more controls, use ``embed(_:)``.
    ///
    /// - Parameters:
    ///   - model: The name of the model to use for generating embeddings.
    ///   - input: The text to generate embeddings for.
    ///   - truncate: If true, truncates the end of each input to fit within context length. Returns error if false and context length is exceeded.
    ///   - options: Additional model parameters as specified in the Modelfile documentation.
    /// - Returns: An `EmbedResponse` containing the generated embeddings and additional information.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func embed(
        model: Model.ID,
        input: String,
        truncate: Bool = true,
        options: [String: Value]? = nil
    ) async throws -> EmbedResponse {
        // An empty string loads the model and generates nothing.
        try await embed(
            model: model, inputs: input.isEmpty ? [] : [input], truncate: truncate, options: options)
    }

    /// Generates embeddings from a model for multiple input texts.
    ///
    /// This method supports batch processing of multiple texts in a single API call,
    /// which is more efficient than making multiple individual calls.
    /// For more controls, use ``embed(_:)``.
    ///
    /// - Parameters:
    ///   - model: The name of the model to use for generating embeddings.
    ///   - inputs: An array of texts to generate embeddings for.
    ///   - truncate: If true, truncates the end of each input to fit within context length. Returns error if false and context length is exceeded.
    ///   - options: Additional model parameters as specified in the Modelfile documentation.
    /// - Returns: An `EmbedResponse` containing the generated embeddings for all inputs and additional information.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func embed(
        model: Model.ID,
        inputs: [String],
        truncate: Bool = true,
        options: [String: Value]? = nil
    ) async throws -> EmbedResponse {
        var request = EmbedRequest(model: model, inputs: inputs.map { EmbedRequest.Input(text: $0) })
        request.truncate = truncate
        request.options = options
        return try await embed(request)
    }
}

// MARK: - System One

extension Client {
    /// Represents a System One response from the model.
    public struct SystemOneResponse: Hashable, Codable, Sendable {
        /// The token usage for a System One request.
        public struct Usage: Hashable, Codable, Sendable {
            /// The total evaluated input tokens, including image positions.
            ///
            /// Shared context is counted again when the model scores questions separately.
            public var inputTokens: Int

            /// The tokens generated internally for scoring.
            ///
            /// This count includes prefix preparation and retries.
            /// It may exceed the question count,
            /// and it is not the length of the JSON response.
            public var outputTokens: Int

            private enum CodingKeys: String, CodingKey {
                case inputTokens = "input_tokens"
                case outputTokens = "output_tokens"
            }

            /// Creates a token usage object.
            ///
            /// - Parameters:
            ///   - inputTokens: The total evaluated input tokens.
            ///   - outputTokens: The tokens generated internally for scoring.
            public init(inputTokens: Int, outputTokens: Int) {
                self.inputTokens = inputTokens
                self.outputTokens = outputTokens
            }
        }

        /// The model used for the request.
        public var model: Model.ID

        /// The answers, keyed by the question names in the request, in the order of the request.
        public var answers: OrderedObject<SystemOne.Answer>

        /// The token usage for the request.
        public var usage: Usage

        /// The number of input tokens read from the cache, if reported by the server.
        public var promptEvalCachedCount: Int?

        private enum CodingKeys: String, CodingKey {
            case model
            case answers
            case usage
            case promptEvalCachedCount = "prompt_eval_cached_count"
        }

        /// Creates a System One response object.
        ///
        /// - Parameters:
        ///   - model: The model used for the request.
        ///   - answers: The answers, keyed by the question names in the request.
        ///   - usage: The token usage for the request.
        public init(
            model: Model.ID, answers: OrderedObject<SystemOne.Answer>, usage: Usage
        ) {
            self.model = model
            self.answers = answers
            self.usage = usage
        }
    }

    /// A request for answers to questions about a state.
    public struct SystemOneRequest: Hashable, Sendable {
        /// The name of a model trained for System One, such as `nimble`.
        public var model: Model.ID

        /// The state that every question is about.
        public var state: SystemOne.Content

        /// The named questions about the state, in the order that the model reads them.
        public var questions: OrderedObject<SystemOne.Question>

        /// The images shared by all questions, in request order.
        ///
        /// Images require a model with vision, such as Clef.
        public var images: [Data]?

        /// How long the model stays in memory after the request.
        public var keepAlive: KeepAlive = .default

        /// Creates a request.
        ///
        /// Set the other properties after you create the request.
        ///
        /// - Parameters:
        ///   - model: The name of a model trained for System One, such as `nimble`.
        ///   - state: The state that every question is about.
        ///   - questions: The named questions about the state.
        public init(
            model: Model.ID,
            state: SystemOne.Content,
            questions: OrderedObject<SystemOne.Question>
        ) {
            self.model = model
            self.state = state
            self.questions = questions
        }

        fileprivate var params: Value.Object {
            var params: Value.Object = [
                "model": .string(model.rawValue),
                "state": state.value,
                "questions": .object(Value.Object(questions.map { ($0.key, $0.value.value) })),
            ]
            params["images"] = images.map(Value.images)
            params["keep_alive"] = keepAlive.value
            return params
        }
    }

    /// Answers choice, yes/no, and scoring questions about a state with a System One model.
    ///
    /// System One requires Ollama v0.35.0 or later,
    /// or v0.40.5 or later for cloud models.
    /// For the current `nimble` model, use v0.40.4 or later.
    ///
    /// - Parameter request: The request.
    /// - Returns: A `SystemOneResponse` containing the answers and token usage.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func systemOne(_ request: SystemOneRequest) async throws -> SystemOneResponse {
        try await fetch(.post, "/v1/systemone", params: request.params)
    }

    /// Answers choice, yes/no, and scoring questions about a state with a System One model.
    ///
    /// System One requires Ollama v0.35.0 or later,
    /// or v0.40.5 or later for cloud models.
    /// For the current `nimble` model, use v0.40.4 or later.
    /// System One returns one JSON response.
    /// Streaming, video, tools, and generation controls are not supported.
    ///
    /// - Parameters:
    ///   - model: The name of a model trained for System One, such as `nimble`.
    ///   - state: The state that every question is about.
    ///   - questions: The named questions about the state.
    ///     Answers are not passed to later questions.
    ///   - images: Optional list of images shared by all questions, in request order.
    ///     Images require a model with vision, such as Clef.
    ///   - keepAlive: Controls how long the model will stay loaded into memory following the request. Defaults to `.default` which uses the server's default (typically 5 minutes).
    /// - Returns: A `SystemOneResponse` containing the answers and token usage.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func systemOne(
        model: Model.ID,
        state: SystemOne.Content,
        questions: OrderedObject<SystemOne.Question>,
        images: [Data]? = nil,
        keepAlive: KeepAlive = .default
    ) async throws -> SystemOneResponse {
        var request = SystemOneRequest(model: model, state: state, questions: questions)
        request.images = images
        request.keepAlive = keepAlive
        return try await systemOne(request)
    }
}

// MARK: - List Models

extension Client {
    /// Represents a response containing information about available models.
    public struct ListModelsResponse: Hashable, Codable, Sendable {
        /// Represents a model.
        public struct Model: Hashable, Codable, Sendable {
            /// The name of the model, as text to show.
            public var name: String
            /// The identifier of the model, for use in other requests.
            public var model: Ollama.Model.ID
            /// The date and time the model was modified.
            public var modifiedAt: Date
            /// The size of the model.
            public var size: Int64
            /// The digest of the model.
            public var digest: String
            /// The details of the model.
            public var details: Ollama.Model.Details
            /// The capabilities of the model (e.g., `"completion"`, `"tools"`),
            /// or `nil` if the server did not report them.
            public var capabilities: Set<Ollama.Model.Capability>?
            /// The name of the model on the remote host, if another server runs the model.
            public var remoteModel: String?
            /// The URL of the host that runs the model, if another server runs it.
            public var remoteHost: String?

            private enum CodingKeys: String, CodingKey {
                case name
                case model
                case remoteModel = "remote_model"
                case remoteHost = "remote_host"
                case modifiedAt = "modified_at"
                case size
                case digest
                case details
                case capabilities
            }

            /// Creates a model object.
            ///
            /// Set the other properties after you create the object.
            ///
            /// - Parameters:
            ///   - name: The name of the model.
            ///   - model: The identifier of the model.
            ///   - modifiedAt: The date and time the model was modified.
            ///   - size: The size of the model.
            ///   - digest: The digest of the model.
            ///   - details: The details of the model.
            public init(
                name: String,
                model: Ollama.Model.ID,
                modifiedAt: Date,
                size: Int64,
                digest: String,
                details: Ollama.Model.Details
            ) {
                self.name = name
                self.model = model
                self.modifiedAt = modifiedAt
                self.size = size
                self.digest = digest
                self.details = details
            }

            public init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                name = try container.decode(String.self, forKey: .name)
                // JSON from version 1 of this package has only the name.
                model = try container.decode(
                    Ollama.Model.ID.self, forKey: container.contains(.model) ? .model : .name)
                modifiedAt = try container.decode(Date.self, forKey: .modifiedAt)
                size = try container.decode(Int64.self, forKey: .size)
                digest = try container.decode(String.self, forKey: .digest)
                details = try container.decode(Ollama.Model.Details.self, forKey: .details)
                capabilities = try container.decodeIfPresent(
                    Set<Ollama.Model.Capability>.self, forKey: .capabilities)
                remoteModel = try container.decodeIfPresent(String.self, forKey: .remoteModel)
                remoteHost = try container.decodeIfPresent(String.self, forKey: .remoteHost)
            }
        }

        /// The models in the response.
        public var models: [Model]

        /// Creates a list models response object.
        /// - Parameters:
        ///   - models: The models in the response.
        public init(models: [Model]) {
            self.models = models
        }
    }

    /// Lists models that are available locally.
    ///
    /// - Returns: A `ListModelsResponse` containing information about available models.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func listModels() async throws -> ListModelsResponse {
        return try await fetch(.get, "/api/tags")
    }
}

// MARK: - List Running Models

extension Client {
    /// Represents a response containing information about running models.
    public struct ListRunningModelsResponse: Hashable, Codable, Sendable {
        /// Represents a running model.
        public struct Model: Hashable, Codable, Sendable {
            /// The name of the model, as text to show.
            public var name: String
            /// The identifier of the model, for use in other requests.
            public var model: Ollama.Model.ID
            /// The size of the running model.
            public var size: Int64
            /// The digest of the running model.
            public var digest: String
            /// The details of the running model.
            public var details: Ollama.Model.Details
            /// The date and time the running model expires.
            ///
            /// A model that stays in memory forever expires after about 292 years.
            public var expiresAt: Date
            /// The size of the running model in VRAM.
            public var sizeVRAM: Int64
            /// The context length the model was loaded with,
            /// or `nil` if the server did not report it.
            ///
            /// A model in the safetensors format can use a longer context than this value.
            public var contextLength: Int?

            private enum CodingKeys: String, CodingKey {
                case name
                case model
                case size
                case digest
                case details
                case expiresAt = "expires_at"
                case sizeVRAM = "size_vram"
                case contextLength = "context_length"
            }

            /// Creates a running model object.
            ///
            /// Set the other properties after you create the object.
            ///
            /// - Parameters:
            ///   - name: The name of the model.
            ///   - model: The identifier of the model.
            ///   - size: The size of the running model.
            ///   - digest: The digest of the running model.
            ///   - details: The details of the running model.
            ///   - expiresAt: The date and time the running model expires.
            ///   - sizeVRAM: The size of the running model in VRAM.
            public init(
                name: String,
                model: Ollama.Model.ID,
                size: Int64,
                digest: String,
                details: Ollama.Model.Details,
                expiresAt: Date,
                sizeVRAM: Int64
            ) {
                self.name = name
                self.model = model
                self.size = size
                self.digest = digest
                self.details = details
                self.expiresAt = expiresAt
                self.sizeVRAM = sizeVRAM
            }
        }

        /// The models in the response.
        public var models: [Model]

        /// Creates a list running models response object.
        ///
        /// - Parameter models: The models in the response.
        public init(models: [Model]) {
            self.models = models
        }
    }

    /// Lists models that are currently loaded into memory.
    ///
    /// - Returns: A `ListRunningModelsResponse` containing information about running models.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func listRunningModels() async throws -> ListRunningModelsResponse {
        return try await fetch(.get, "/api/ps")
    }
}

// MARK: - Progress

extension Client {
    /// The progress of a request that pulls, pushes, or creates a model.
    public struct ProgressResponse: Hashable, Codable, Sendable {
        /// A description of the current step, such as `pulling manifest`.
        ///
        /// The server can add or change these descriptions,
        /// so show them to the user but do not depend on their text.
        /// The last status of a complete request is `success`.
        public var status: String

        /// The digest of the layer that the server transfers.
        public var digest: String?

        /// The size of the layer in bytes.
        public var total: Int64?

        /// The number of bytes that the server transferred.
        ///
        /// The server omits this value when it is zero.
        /// The value can decrease when the server repeats a part of the transfer.
        public var completed: Int64?

        /// Creates a progress object.
        ///
        /// - Parameter status: A description of the current step.
        public init(status: String) {
            self.status = status
        }

        /// The part of the current layer that the server transferred, from 0 to 1,
        /// or `nil` if the current step does not transfer a layer.
        ///
        /// A model can have more than one layer.
        public var fractionCompleted: Double? {
            guard let total, total > 0 else { return nil }
            return Double(completed ?? 0) / Double(total)
        }

        fileprivate var isSuccess: Bool { status == "success" }
    }

    private func progressStream(
        _ path: String, params: Value.Object
    ) -> ResponseStream<ProgressResponse> {
        fetchStream(.post, path, params: params) { $0.isSuccess }
    }

    /// Sends a request and waits until its progress stream is complete.
    ///
    /// The request uses a stream, because a response without a stream
    /// sends no data until the server completes the work,
    /// and `URLSession` stops a request that receives no data.
    private func waitForSuccess(_ path: String, params: Value.Object) async throws {
        for try await _ in progressStream(path, params: params) {}
    }
}

// MARK: - Create Model

extension Client {
    /// A request to create a model from an existing model or from files.
    ///
    /// To create a model from files, upload them first:
    ///
    /// ```swift
    /// let digest = try await client.uploadBlob(contentsOf: url)
    ///
    /// var request = Client.CreateModelRequest(name: "my-model")
    /// request.files = ["model.gguf": digest]
    /// try await client.createModel(request)
    /// ```
    public struct CreateModelRequest: Hashable, Sendable {
        /// The name of the model to create.
        public var name: Model.ID

        /// The name of an existing model to create the new model from.
        public var from: String?

        /// The digests of the files to create the model from, by the name of the file.
        ///
        /// To upload a file, use ``Client/uploadBlob(contentsOf:)``.
        public var files: [String: String]?

        /// The digests of the files of a draft model, by the name of the file.
        ///
        /// The server uses a draft model to generate tokens faster.
        public var draftFiles: [String: String]?

        /// The type that the server converts the weights of safetensors files to, such as `nvfp4`.
        public var quantize: String?

        /// The type that the server converts the weights of the draft files to.
        public var draftQuantize: String?

        /// A system prompt for the new model.
        public var system: String?

        /// A prompt template for the new model.
        ///
        /// Many models have a built-in renderer or a chat template in their file.
        /// For a chat with such a model, the server can ignore this template and does not report it.
        /// ``Client/generate(_:)`` uses the template of its request with each model.
        public var template: String?

        /// The name of the built-in renderer that formats the prompt.
        public var renderer: String?

        /// The name of the built-in parser that reads the output.
        public var parser: String?

        /// Model parameters, such as `temperature`.
        public var parameters: [String: Value]?

        /// Message history to include in the new model.
        public var messages: [Chat.Message]?

        /// The licenses of the new model.
        public var licenses: [String]?

        /// Capabilities to add to the ones that the server finds in the model.
        public var capabilities: Set<Model.Capability>?

        /// The earliest version of Ollama that can run the model, such as `0.40.0`.
        public var requires: String?

        /// Creates a request.
        ///
        /// Set ``from`` or ``files``, and the other properties, after you create the request.
        ///
        /// - Parameter name: The name of the model to create.
        public init(name: Model.ID) {
            self.name = name
        }

        fileprivate var params: Value.Object {
            func object(_ strings: [String: String]) -> Value {
                .object(Value.Object(strings.mapValues { .string($0) }))
            }

            var params: Value.Object = ["model": .string(name.rawValue), "stream": true]
            params["from"] = from.map { .string($0) }
            params["files"] = files.map(object)
            params["draft_files"] = draftFiles.map(object)
            params["quantize"] = quantize.map { .string($0) }
            params["draft_quantize"] = draftQuantize.map { .string($0) }
            params["system"] = system.map { .string($0) }
            params["template"] = template.map { .string($0) }
            params["renderer"] = renderer.map { .string($0) }
            params["parser"] = parser.map { .string($0) }
            params["parameters"] = parameters.map { .object(Value.Object($0)) }
            params["messages"] = messages.map { .array($0.map(\.value)) }
            params["license"] = licenses.map { .array($0.map { .string($0) }) }
            params["capabilities"] = capabilities.map {
                .array($0.sorted().map { .string($0.rawValue) })
            }
            params["requires"] = requires.map { .string($0) }
            return params
        }
    }

    /// Creates a model.
    ///
    /// To show the progress, use ``createModelStream(_:)``.
    ///
    /// - Parameter request: The request.
    /// - Throws: An error if the server cannot create the model.
    public func createModel(_ request: CreateModelRequest) async throws {
        try await waitForSuccess("/api/create", params: request.params)
    }

    /// Creates a model, and reports the progress.
    ///
    /// If the server must download the model in ``CreateModelRequest/from``,
    /// the stream can contain the status `success` more than once.
    ///
    /// - Parameter request: The request.
    /// - Returns: A stream of progress objects.
    ///   The stream throws an error if the server cannot create the model.
    public func createModelStream(
        _ request: CreateModelRequest
    ) -> ResponseStream<ProgressResponse> {
        progressStream("/api/create", params: request.params)
    }

    /// Creates a model from an existing model.
    ///
    /// For more controls, use ``createModel(_:)``.
    ///
    /// - Parameters:
    ///   - name: The name of the model to create.
    ///   - from: The name of an existing model to create the new model from.
    ///   - system: A system prompt for the new model.
    ///   - template: A prompt template for the new model. The server can ignore it, see ``CreateModelRequest/template``.
    ///   - parameters: Model parameters, such as `temperature`.
    ///   - messages: Message history to include in the new model.
    /// - Throws: An error if the server cannot create the model.
    public func createModel(
        name: Model.ID,
        from: String,
        system: String? = nil,
        template: String? = nil,
        parameters: [String: Value]? = nil,
        messages: [Chat.Message]? = nil
    ) async throws {
        var request = CreateModelRequest(name: name)
        request.from = from
        request.system = system
        request.template = template
        request.parameters = parameters
        request.messages = messages
        try await createModel(request)
    }
}

// MARK: - Copy Model

extension Client {
    /// Copies a model.
    ///
    /// - Parameters:
    ///   - source: The name of the source model.
    ///   - destination: The name of the destination model.
    /// - Returns: The result of the copy.
    ///   The status is `success`, or a warning if the server copied only a part of the model.
    /// - Throws: An error if the server cannot copy the model.
    @discardableResult
    public func copyModel(source: String, destination: String) async throws -> ProgressResponse {
        let params: Value.Object = [
            "source": .string(source),
            "destination": .string(destination),
        ]
        let (data, response) = try await send(.post, "/api/copy", params: params)
        // Ollama v0.35.0 and earlier versions send no body.
        guard !data.isEmpty else { return ProgressResponse(status: "success") }
        return try decode(ProgressResponse.self, from: data, response: response)
    }
}

// MARK: - Delete Model

extension Client {
    /// Deletes a model and its data.
    ///
    /// - Parameter id: The name of the model to delete.
    /// - Throws: An error if the server cannot delete the model.
    public func deleteModel(_ id: Model.ID) async throws {
        try await send(.delete, "/api/delete", params: ["model": .string(id.rawValue)])
    }
}

// MARK: - Pull Model

extension Client {
    /// Downloads a model from the Ollama library.
    ///
    /// To show the progress of the download, use ``pullModelStream(_:insecure:)``.
    ///
    /// - Parameters:
    ///   - id: The name of the model to pull.
    ///   - insecure: If true, the server uses HTTP without encryption to connect to the library. Only use this if you are pulling from your own library during development.
    /// - Throws: An error if the server cannot pull the model.
    ///
    /// - Note: Cancelled pulls are resumed from where they left off, and multiple calls will share the same download progress.
    public func pullModel(
        _ id: Model.ID,
        insecure: Bool = false
    ) async throws {
        try await waitForSuccess("/api/pull", params: createTransferParams(id, insecure: insecure))
    }

    /// Downloads a model from the Ollama library, and reports the progress.
    ///
    /// ```swift
    /// for try await progress in client.pullModelStream("qwen3.5:4b") {
    ///     if let fraction = progress.fractionCompleted {
    ///         print("\(progress.status): \(fraction.formatted(.percent))")
    ///     } else {
    ///         print(progress.status)
    ///     }
    /// }
    /// ```
    ///
    /// - Parameters:
    ///   - id: The name of the model to pull.
    ///   - insecure: If true, the server uses HTTP without encryption to connect to the library. Only use this if you are pulling from your own library during development.
    /// - Returns: A stream of progress objects.
    ///   The stream throws an error if the server cannot pull the model.
    ///
    /// - Note: Cancelled pulls are resumed from where they left off, and multiple calls will share the same download progress.
    public func pullModelStream(
        _ id: Model.ID,
        insecure: Bool = false
    ) -> ResponseStream<ProgressResponse> {
        progressStream("/api/pull", params: createTransferParams(id, insecure: insecure))
    }

    private func createTransferParams(_ id: Model.ID, insecure: Bool) -> Value.Object {
        [
            "model": .string(id.rawValue),
            "insecure": .bool(insecure),
            "stream": true,
        ]
    }
}

// MARK: - Push Model

extension Client {
    /// Uploads a model to a model library.
    ///
    /// To show the progress of the upload, use ``pushModelStream(_:insecure:)``.
    ///
    /// - Parameters:
    ///   - id: The name of the model to push in the form of "namespace/model:tag".
    ///   - insecure: If true, the server uses HTTP without encryption to connect to the library. Only use this if you are pushing to your library during development.
    /// - Throws: An error if the server cannot push the model.
    ///
    /// - Note: Requires an account on ollama.com and a public key that you add to it first.
    public func pushModel(
        _ id: Model.ID,
        insecure: Bool = false
    ) async throws {
        try await waitForSuccess("/api/push", params: createTransferParams(id, insecure: insecure))
    }

    /// Uploads a model to a model library, and reports the progress.
    ///
    /// - Parameters:
    ///   - id: The name of the model to push in the form of "namespace/model:tag".
    ///   - insecure: If true, the server uses HTTP without encryption to connect to the library. Only use this if you are pushing to your library during development.
    /// - Returns: A stream of progress objects.
    ///   The stream throws an error if the server cannot push the model.
    ///
    /// - Note: Requires an account on ollama.com and a public key that you add to it first.
    public func pushModelStream(
        _ id: Model.ID,
        insecure: Bool = false
    ) -> ResponseStream<ProgressResponse> {
        progressStream("/api/push", params: createTransferParams(id, insecure: insecure))
    }
}

// MARK: - Show Model

extension Client {
    /// A response containing information about a model.
    public struct ShowModelResponse: Hashable, Codable, Sendable {
        /// Information about a tensor of a model.
        public struct Tensor: Hashable, Codable, Sendable {
            /// The name of the tensor.
            public var name: String

            /// The type of the values, such as `F16`.
            public var type: String

            /// The size of each dimension.
            public var shape: [UInt64]

            /// Creates a tensor object.
            ///
            /// - Parameters:
            ///   - name: The name of the tensor.
            ///   - type: The type of the values.
            ///   - shape: The size of each dimension.
            public init(name: String, type: String, shape: [UInt64]) {
                self.name = name
                self.type = type
                self.shape = shape
            }
        }

        /// The contents of the Modelfile for the model.
        ///
        /// Empty if the server does not report it, which can occur with a cloud model.
        public var modelfile: String

        /// The model parameters.
        public var parameters: String?

        /// The prompt template used by the model.
        ///
        /// Empty if the server does not report it, which can occur with a cloud model.
        public var template: String

        /// Where the prompt format of the model comes from, such as `renderer` or `go_template`.
        ///
        /// If the source is `renderer` or `renderer_parser`, the server does not use ``template``.
        public var templateSource: String?

        /// The name of the built-in renderer that formats the prompt, if any.
        public var renderer: String?

        /// The name of the built-in parser that reads the output, if any.
        public var parser: String?

        /// The system prompt of the model, if any.
        public var system: String?

        /// The message history of the model, if any.
        public var messages: [Chat.Message]?

        /// The licenses of the model, if any.
        public var licenses: [String]?

        /// Detailed information about the model.
        public var details: Model.Details

        /// Additional model information.
        public var info: [String: Value]

        /// Information about the projector of a multimodal model, if any.
        public var projectorInfo: [String: Value]?

        /// The tensors of the model, if the request asks for all information.
        public var tensors: [Tensor]?

        /// Model capabilities (e.g., `"completion"`, `"vision"`).
        public var capabilities: Set<Model.Capability>

        /// The values that the model accepts for `think`,
        /// or `nil` if the server does not know them.
        public var thinking: Model.Thinking?

        /// The voices of a speech model, if any.
        public var voices: [String]?

        /// The name of the model on the remote host, if another server runs the model.
        public var remoteModel: String?

        /// The URL of the host that runs the model, if another server runs it.
        public var remoteHost: String?

        /// The date and time the model was modified.
        public var modifiedAt: Date?

        /// The earliest version of Ollama that can run the model, if any.
        public var requires: String?

        /// The context length that the server uses for the model,
        /// or `nil` if the server does not know it before it loads the model.
        public var servingContextLength: Int?

        private enum CodingKeys: String, CodingKey {
            case modelfile
            case parameters
            case template
            case templateSource = "template_source"
            case renderer
            case parser
            case system
            case messages
            case licenses
            case details
            case info = "model_info"
            case projectorInfo = "projector_info"
            case tensors
            case capabilities
            case thinking
            case voices
            case remoteModel = "remote_model"
            case remoteHost = "remote_host"
            case modifiedAt = "modified_at"
            case requires
            case servingContextLength = "serving_context_length"
        }

        private enum DeprecatedCodingKeys: String, CodingKey {
            case license
        }

        /// Creates a show model response object.
        ///
        /// Set the other properties after you create the object.
        ///
        /// - Parameters:
        ///   - modelfile: The contents of the Modelfile for the model.
        ///   - parameters: The model parameters.
        ///   - template: The prompt template used by the model.
        ///   - details: Detailed information about the model.
        ///   - info: Additional model information.
        ///   - capabilities: The capabilities of the model.
        public init(
            modelfile: String,
            parameters: String?,
            template: String,
            details: Model.Details,
            info: [String: Value],
            capabilities: Set<Model.Capability>
        ) {
            self.modelfile = modelfile
            self.parameters = parameters
            self.template = template
            self.details = details
            self.info = info
            self.capabilities = capabilities
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)

            // The server omits these values if they are empty.
            modelfile = try container.decodeIfPresent(String.self, forKey: .modelfile) ?? ""
            template = try container.decodeIfPresent(String.self, forKey: .template) ?? ""
            info = try container.decodeIfPresent([String: Value].self, forKey: .info) ?? [:]
            capabilities =
                try container.decodeIfPresent(Set<Model.Capability>.self, forKey: .capabilities) ?? []

            details = try container.decode(Model.Details.self, forKey: .details)
            parameters = try container.decodeIfPresent(String.self, forKey: .parameters)
            templateSource = try container.decodeIfPresent(String.self, forKey: .templateSource)
            renderer = try container.decodeIfPresent(String.self, forKey: .renderer)
            parser = try container.decodeIfPresent(String.self, forKey: .parser)
            system = try container.decodeIfPresent(String.self, forKey: .system)
            messages = try container.decodeIfPresent([Chat.Message].self, forKey: .messages)
            // An earlier server has one string for all licenses.
            licenses =
                try container.decodeIfPresent([String].self, forKey: .licenses)
                ?? decoder.container(keyedBy: DeprecatedCodingKeys.self)
                .decodeIfPresent(String.self, forKey: .license).map { [$0] }
            projectorInfo = try container.decodeIfPresent(
                [String: Value].self, forKey: .projectorInfo)
            tensors = try container.decodeIfPresent([Tensor].self, forKey: .tensors)
            thinking = try container.decodeIfPresent(Model.Thinking.self, forKey: .thinking)
            voices = try container.decodeIfPresent([String].self, forKey: .voices)
            remoteModel = try container.decodeIfPresent(String.self, forKey: .remoteModel)
            remoteHost = try container.decodeIfPresent(String.self, forKey: .remoteHost)
            modifiedAt = try container.decodeIfPresent(Date.self, forKey: .modifiedAt)
            requires = try container.decodeIfPresent(String.self, forKey: .requires)
            servingContextLength = try container.decodeIfPresent(
                Int.self, forKey: .servingContextLength)
        }
    }

    /// A request for information about a model.
    public struct ShowModelRequest: Hashable, Sendable {
        /// The identifier of the model to show information for.
        public var model: Model.ID

        /// Whether the response includes the tensors and the complete tokenizer data.
        public var verbose = false

        /// Creates a request.
        ///
        /// Set the other properties after you create the request.
        ///
        /// - Parameter model: The identifier of the model to show information for.
        public init(model: Model.ID) {
            self.model = model
        }

        fileprivate var params: Value.Object {
            var params: Value.Object = ["model": .string(model.rawValue)]
            params["verbose"] = verbose ? true : nil
            return params
        }
    }

    /// Shows information about a model.
    ///
    /// - Parameter request: The request.
    /// - Returns: A `ShowModelResponse` containing details about the model.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func showModel(_ request: ShowModelRequest) async throws -> ShowModelResponse {
        try await fetch(.post, "/api/show", params: request.params)
    }

    /// Shows information about a model.
    ///
    /// - Parameter id: The identifier of the model to show information for.
    /// - Returns: A `ShowModelResponse` containing details about the model.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func showModel(_ id: Model.ID) async throws -> ShowModelResponse {
        try await showModel(ShowModelRequest(model: id))
    }
}

// MARK: - Get Ollama Version
extension Client {
    /// A response containing the version of the Ollama server.
    public struct VersionResponse: Hashable, Codable, Sendable {
        /// The Ollama version.
        public var version: String

        /// Creates a version response object.
        ///
        /// - Parameter version: The Ollama version.
        public init(version: String) {
            self.version = version
        }
    }

    /// Get the running version of the Ollama server.
    ///
    /// - Returns: A `VersionResponse` containing the ollama version.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func version() async throws -> VersionResponse {
        return try await fetch(.get, "/api/version")
    }
}
