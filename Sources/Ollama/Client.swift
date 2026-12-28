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
/// The client sends requests and decodes responses outside the main actor.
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

    /// The underlying client session.
    let session: URLSession

    /// Creates a client with the specified session, host, and user agent.
    ///
    /// Requests skip the URL cache of the session.
    ///
    /// - Parameters:
    ///   - session: The underlying client session.
    ///     Defaults to a session with the default configuration and no URL cache.
    ///   - host: The host URL to use for requests. Do not include `/api`.
    ///   - userAgent: The value for the `User-Agent` header sent in requests, if any. Defaults to `nil`.
    public init(
        session: URLSession = Client.makeDefaultSession(),
        host: URL,
        userAgent: String? = nil
    ) {
        var host = host
        if !host.path.hasSuffix("/") {
            host = host.appendingPathComponent("")
        }

        self.host = host
        self.userAgent = userAgent
        self.session = session
    }

    @usableFromInline
    static func makeDefaultSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    /// Represents errors that can occur during API operations.
    public enum Error: Swift.Error, CustomStringConvertible {
        /// An error encountered while constructing the request.
        case requestError(String)

        /// An error returned by the Ollama HTTP API.
        case responseError(response: HTTPURLResponse, detail: String)

        /// An error encountered while decoding the response.
        case decodingError(response: HTTPURLResponse, detail: String)

        /// An unexpected error.
        case unexpectedError(String)

        // MARK: CustomStringConvertible

        public var description: String {
            switch self {
            case .requestError(let detail):
                return "Request error: \(detail)"
            case .responseError(let response, let detail):
                return "Response error (Status \(response.statusCode)): \(detail)"
            case .decodingError(let response, let detail):
                return "Decoding error (Status \(response.statusCode)): \(detail)"
            case .unexpectedError(let detail):
                return "Unexpected error: \(detail)"
            }
        }
    }

    private struct ErrorResponse: Decodable {
        let error: String
    }

    enum Method: String, Hashable {
        case get = "GET"
        case post = "POST"
        case delete = "DELETE"
    }

    func fetch<T: Decodable>(
        _ method: Method,
        _ path: String,
        params: [String: Value]? = nil
    ) async throws -> T {
        let request = try createRequest(method, path, params: params)
        let (data, response) = try await session.data(for: request)
        let httpResponse = try validateResponse(response)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601WithFractionalSeconds

        switch httpResponse.statusCode {
        case 200..<300:
            if T.self == Bool.self {
                // If T is Bool, we return true for successful response
                return true as! T
            } else if data.isEmpty {
                throw Error.responseError(response: httpResponse, detail: "Empty response body")
            } else {
                do {
                    return try decoder.decode(T.self, from: data)
                } catch {
                    throw Error.decodingError(
                        response: httpResponse,
                        detail: "Error decoding response: \(error.localizedDescription)"
                    )
                }
            }
        default:
            if T.self == Bool.self {
                return false as! T
            }

            if let errorDetail = try? JSONDecoder().decode(ErrorResponse.self, from: data) {
                throw Error.responseError(response: httpResponse, detail: errorDetail.error)
            }

            if let string = String(data: data, encoding: .utf8) {
                throw Error.responseError(response: httpResponse, detail: string)
            }

            throw Error.responseError(response: httpResponse, detail: "Invalid response")
        }
    }

    func fetchStream<T: Decodable & Sendable>(
        _ method: Method,
        _ path: String,
        params: [String: Value]? = nil
    ) -> AsyncThrowingStream<T, Swift.Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601WithFractionalSeconds

                do {
                    let request = try createRequest(method, path, params: params)
                    let (bytes, response) = try await session.bytes(for: request)
                    let httpResponse = try validateResponse(response)

                    guard (200..<300).contains(httpResponse.statusCode) else {
                        var errorData = Data()
                        for try await byte in bytes {
                            errorData.append(byte)
                        }

                        if let errorDetail = try? decoder.decode(
                            ErrorResponse.self, from: errorData)
                        {
                            throw Error.responseError(
                                response: httpResponse, detail: errorDetail.error)
                        }

                        if let string = String(data: errorData, encoding: .utf8) {
                            throw Error.responseError(response: httpResponse, detail: string)
                        }

                        throw Error.responseError(
                            response: httpResponse, detail: "Invalid response")
                    }

                    func decode(_ chunk: Data) throws -> T {
                        do {
                            return try decoder.decode(T.self, from: chunk)
                        } catch {
                            if let failure = try? decoder.decode(ErrorResponse.self, from: chunk) {
                                throw Error.responseError(response: httpResponse, detail: failure.error)
                            }
                            throw error
                        }
                    }

                    var buffer = Data()

                    for try await byte in bytes {
                        buffer.append(byte)

                        // Look for newline to separate JSON objects
                        while let newlineIndex = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                            let chunk = buffer[..<newlineIndex]
                            buffer = buffer[buffer.index(after: newlineIndex)...]

                            if !chunk.isEmpty {
                                let decoded = try decode(chunk)
                                continuation.yield(decoded)
                            }
                        }
                    }

                    if !buffer.isEmpty {
                        let decoded = try decode(buffer)
                        continuation.yield(decoded)
                    }

                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func createRequest(
        _ method: Method,
        _ path: String,
        params: [String: Value]? = nil
    ) throws -> URLRequest {
        var urlComponents = URLComponents(
            url: host.appending(path: path), resolvingAgainstBaseURL: true)

        var httpBody: Data? = nil
        switch method {
        case .get:
            if let params {
                var queryItems: [URLQueryItem] = []
                for (key, value) in params {
                    queryItems.append(URLQueryItem(name: key, value: value.description))
                }
                urlComponents?.queryItems = queryItems
            }
        case .post, .delete:
            if let params {
                let encoder = JSONEncoder()
                httpBody = try encoder.encode(params)
            }
        }

        guard let url = urlComponents?.url else {
            throw Error.requestError(
                #"Unable to construct URL with host "\#(host)" and path "\#(path)""#)
        }
        var request: URLRequest = URLRequest(url: url)
        request.httpMethod = method.rawValue

        // Skip the URL cache, also if the caller's session has one.
        // The header prevents the storage of the request, the response, and a permanent redirect.
        // The policy prevents the use and the update of an existing entry.
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.cachePolicy = .reloadIgnoringLocalCacheData

        request.addValue("application/json", forHTTPHeaderField: "Accept")
        if let userAgent {
            request.addValue(userAgent, forHTTPHeaderField: "User-Agent")
        }

        if let httpBody {
            request.httpBody = httpBody
            request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        return request
    }

    private func validateResponse(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw Error.unexpectedError("Response is not HTTPURLResponse")
        }
        return httpResponse
    }
}

// MARK: - Generate

extension Client {
    public struct GenerateResponse: Hashable, Codable, Sendable {
        public let model: Model.ID
        public let createdAt: Date
        public let response: String
        public let done: Bool
        public let context: [Int]?
        public let thinking: String?
        public let totalDuration: TimeInterval?
        public let loadDuration: TimeInterval?
        public let promptEvalCount: Int?
        /// The number of prompt tokens read from the cache, if reported by the server.
        public let promptEvalCachedCount: Int?
        public let promptEvalDuration: TimeInterval?
        public let evalCount: Int?
        public let evalDuration: TimeInterval?

        enum CodingKeys: String, CodingKey {
            case model
            case createdAt = "created_at"
            case response
            case done
            case context
            case thinking
            case totalDuration = "total_duration"
            case loadDuration = "load_duration"
            case promptEvalCount = "prompt_eval_count"
            case promptEvalCachedCount = "prompt_eval_cached_count"
            case promptEvalDuration = "prompt_eval_duration"
            case evalCount = "eval_count"
            case evalDuration = "eval_duration"
        }

        /// Creates a generate response object.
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
        ///   - promptEvalCachedCount: The number of prompt tokens read from the cache.
        public init(
            model: Model.ID,
            createdAt: Date,
            response: String,
            done: Bool,
            context: [Int]? = nil,
            thinking: String? = nil,
            totalDuration: TimeInterval? = nil,
            loadDuration: TimeInterval? = nil,
            promptEvalCount: Int? = nil,
            promptEvalDuration: TimeInterval? = nil,
            evalCount: Int? = nil,
            evalDuration: TimeInterval? = nil,
            promptEvalCachedCount: Int? = nil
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
            self.promptEvalCachedCount = promptEvalCachedCount
        }
    }

    /// Generates a response for a given prompt with a provided model.
    ///
    /// - Parameters:
    ///   - model: The name of the model to use for generation.
    ///   - prompt: The prompt to generate a response for.
    ///   - images: Optional list of base64-encoded images (for multimodal models).
    ///   - format: Optional format specification. Can be either a string ("json") or a JSON schema to constrain the model's output.
    ///   - options: Additional model parameters as specified in the Modelfile documentation.
    ///   - system: System message to override what is defined in the Modelfile.
    ///   - template: The prompt template to use (overrides what is defined in the Modelfile).
    ///   - context: The context parameter returned from a previous request to keep a short conversational memory.
    ///   - raw: If true, no formatting will be applied to the prompt.
    ///   - think: If true, the model will think about the response before responding. Requires thinking support from the model.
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
        think: Bool? = nil,
        keepAlive: KeepAlive = .default
    ) async throws -> GenerateResponse {
        let params = createGenerateParams(
            model: model,
            prompt: prompt,
            images: images,
            format: format,
            options: options,
            system: system,
            template: template,
            context: context,
            raw: raw,
            think: think,
            keepAlive: keepAlive,
            stream: false
        )
        return try await fetch(.post, "/api/generate", params: params)
    }

    /// Generates a streaming response for a given prompt with a provided model.
    ///
    /// - Parameters:
    ///   - model: The name of the model to use for generation.
    ///   - prompt: The prompt to generate a response for.
    ///   - images: Optional list of base64-encoded images (for multimodal models).
    ///   - format: The format to return a response in. Currently, the only accepted value is "json".
    ///   - options: Additional model parameters as specified in the Modelfile documentation.
    ///   - system: System message to override what is defined in the Modelfile.
    ///   - template: The prompt template to use (overrides what is defined in the Modelfile).
    ///   - context: The context parameter returned from a previous request to keep a short conversational memory.
    ///   - raw: If true, no formatting will be applied to the prompt.
    ///   - think: If true, the model will think about the response before responding. Requires thinking support from the model.
    ///   - keepAlive: Controls how long the model will stay loaded into memory following the request. Defaults to `.default` which uses the server's default (typically 5 minutes).
    /// - Returns: An async throwing stream of `GenerateResponse` objects containing generated text chunks and additional information.
    /// - Throws: An error if the request fails or responses cannot be decoded.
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
        think: Bool? = nil,
        keepAlive: KeepAlive = .default
    ) -> AsyncThrowingStream<GenerateResponse, Swift.Error> {
        let params = createGenerateParams(
            model: model,
            prompt: prompt,
            images: images,
            format: format,
            options: options,
            system: system,
            template: template,
            context: context,
            raw: raw,
            think: think,
            keepAlive: keepAlive,
            stream: true
        )
        return fetchStream(.post, "/api/generate", params: params)
    }

    private func createGenerateParams(
        model: Model.ID,
        prompt: String,
        images: [Data]?,
        format: Value?,
        options: [String: Value]?,
        system: String?,
        template: String?,
        context: [Int]?,
        raw: Bool,
        think: Bool?,
        keepAlive: KeepAlive,
        stream: Bool
    ) -> [String: Value] {
        var params: [String: Value] = [
            "model": .string(model.rawValue),
            "prompt": .string(prompt),
            "stream": .bool(stream),
            "raw": .bool(raw),
        ]

        if let images = images {
            params["images"] = .array(images.map { .string($0.base64EncodedString()) })
        }
        if let format = format {
            params["format"] = format
        }
        if let options = options {
            params["options"] = .object(options)
        }
        if let system = system {
            params["system"] = .string(system)
        }
        if let template = template {
            params["template"] = .string(template)
        }
        if let context = context {
            params["context"] = .array(context.map { .double(Double($0)) })
        }
        if let think = think {
            params["think"] = .bool(think)
        }
        if let keepAliveValue = keepAlive.value {
            params["keep_alive"] = keepAliveValue
        }

        return params
    }
}

// MARK: - Chat

extension Client {
    /// Represents a chat response from the model.
    public struct ChatResponse: Hashable, Codable, Sendable {
        /// The model used for the chat.
        public let model: Model.ID
        /// The date and time the response was created.
        public let createdAt: Date
        /// The message of the chat.
        public let message: Chat.Message
        /// Whether the chat is complete.
        public let done: Bool

        /// The total duration of the chat.
        public let totalDuration: TimeInterval?
        /// The load duration of the chat.
        public let loadDuration: TimeInterval?
        /// The prompt evaluation count of the chat.
        public let promptEvalCount: Int?
        /// The number of prompt tokens read from the cache, if reported by the server.
        public let promptEvalCachedCount: Int?
        /// The prompt evaluation duration of the chat.
        public let promptEvalDuration: TimeInterval?
        /// The evaluation count of the chat.
        public let evalCount: Int?
        /// The evaluation duration of the chat.
        public let evalDuration: TimeInterval?

        private enum CodingKeys: String, CodingKey {
            case model
            case createdAt = "created_at"
            case message
            case done
            case totalDuration = "total_duration"
            case loadDuration = "load_duration"
            case promptEvalCount = "prompt_eval_count"
            case promptEvalCachedCount = "prompt_eval_cached_count"
            case promptEvalDuration = "prompt_eval_duration"
            case evalCount = "eval_count"
            case evalDuration = "eval_duration"
        }

        /// Creates a chat response object.
        /// - Parameters:
        ///   - model: The model used for the chat.
        ///   - createdAt: The date and time the response was created.
        ///   - message: The message of the chat.
        ///   - done: Whether the chat is complete.
        ///   - totalDuration: The total duration of the chat.
        ///   - loadDuration: The load duration of the chat.
        ///   - promptEvalCount: The prompt evaluation count of the chat.
        ///   - promptEvalDuration: The prompt evaluation duration of the chat.
        ///   - evalCount: The evaluation count of the chat.
        ///   - evalDuration: The evaluation duration of the chat.
        ///   - promptEvalCachedCount: The number of prompt tokens read from the cache.
        public init(
            model: Model.ID,
            createdAt: Date,
            message: Chat.Message,
            done: Bool,
            totalDuration: TimeInterval? = nil,
            loadDuration: TimeInterval? = nil,
            promptEvalCount: Int? = nil,
            promptEvalDuration: TimeInterval? = nil,
            evalCount: Int? = nil,
            evalDuration: TimeInterval? = nil,
            promptEvalCachedCount: Int? = nil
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
            self.promptEvalCachedCount = promptEvalCachedCount
        }
    }

    /// Generates the next message in a chat with a provided model.
    ///
    /// - Parameters:
    ///   - model: The name of the model to use for the chat.
    ///   - messages: The messages of the chat, used to keep a chat memory.
    ///   - options: Additional model parameters as specified in the Modelfile documentation.
    ///   - template: The prompt template to use (overrides what is defined in the Modelfile).
    ///   - format: Optional format specification. Can be either a string ("json") or a JSON schema to constrain the model's output.
    ///   - tools: Optional array of tools that can be called by the model.
    ///   - think: If true, the model will think about the response before responding. Requires thinking support from the model.
    ///   - keepAlive: Controls how long the model will stay loaded into memory following the request. Defaults to `.default` which uses the server's default (typically 5 minutes).
    /// - Returns: A `ChatResponse` containing the generated message and additional information.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func chat(
        model: Model.ID,
        messages: [Chat.Message],
        options: [String: Value]? = nil,
        template: String? = nil,
        format: Value? = nil,
        tools: [any ToolProtocol]? = nil,
        think: Bool? = nil,
        keepAlive: KeepAlive = .default
    ) async throws -> ChatResponse {
        let params = try createChatParams(
            model: model,
            messages: messages,
            options: options,
            template: template,
            format: format,
            tools: tools,
            think: think,
            keepAlive: keepAlive,
            stream: false
        )
        return try await fetch(.post, "/api/chat", params: params)
    }

    /// Generates a streaming chat response with a provided model.
    ///
    /// - Parameters:
    ///   - model: The name of the model to use for the chat.
    ///   - messages: The messages of the chat, used to keep a chat memory.
    ///   - options: Additional model parameters as specified in the Modelfile documentation.
    ///   - template: The prompt template to use (overrides what is defined in the Modelfile).
    ///   - format: Optional format specification. Can be either a string ("json") or a JSON schema to constrain the model's output.
    ///   - tools: Optional array of tools that can be called by the model.
    ///   - think: If true, the model will think about the response before responding. Requires thinking support from the model.
    ///   - keepAlive: Controls how long the model will stay loaded into memory following the request. Defaults to `.default` which uses the server's default (typically 5 minutes).
    /// - Returns: An async throwing stream of `ChatResponse` objects containing generated message chunks and additional information.
    /// - Throws: An error if the request fails or responses cannot be decoded.
    public func chatStream(
        model: Model.ID,
        messages: [Chat.Message],
        options: [String: Value]? = nil,
        template: String? = nil,
        format: Value? = nil,
        tools: [any ToolProtocol]? = nil,
        think: Bool? = nil,
        keepAlive: KeepAlive = .default
    ) throws -> AsyncThrowingStream<ChatResponse, Swift.Error> {
        let params = try createChatParams(
            model: model,
            messages: messages,
            options: options,
            template: template,
            format: format,
            tools: tools,
            think: think,
            keepAlive: keepAlive,
            stream: true
        )
        return fetchStream(.post, "/api/chat", params: params)
    }

    private func createChatParams(
        model: Model.ID,
        messages: [Chat.Message],
        options: [String: Value]?,
        template: String?,
        format: Value?,
        tools: [any ToolProtocol]?,
        think: Bool?,
        keepAlive: KeepAlive,
        stream: Bool
    ) throws -> [String: Value] {
        var params: [String: Value] = [
            "model": .string(model.rawValue),
            "messages": try Value(messages),
            "stream": .bool(stream),
        ]

        if let options {
            params["options"] = .object(options)
        }

        if let template {
            params["template"] = .string(template)
        }

        if let format {
            params["format"] = format
        }

        if let tools {
            params["tools"] = .array(try tools.map { try Value($0.schema) })
        }

        if let think = think {
            params["think"] = .bool(think)
        }

        if let keepAliveValue = keepAlive.value {
            params["keep_alive"] = keepAliveValue
        }

        return params
    }
}

// MARK: - Embeddings

extension Client {
    public struct EmbedResponse: Decodable, Sendable {
        public let model: Model.ID
        public let embeddings: Embeddings
        public let totalDuration: TimeInterval?
        public let loadDuration: TimeInterval?
        public let promptEvalCount: Int?

        enum CodingKeys: String, CodingKey {
            case model
            case embeddings
            case totalDuration = "total_duration"
            case loadDuration = "load_duration"
            case promptEvalCount = "prompt_eval_count"
        }
    }

    /// Generates embeddings from a model for the given input.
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
    )
        async throws -> EmbedResponse
    {
        var params: [String: Value] = [
            "model": .string(model.rawValue),
            "input": .string(input),
            "truncate": .bool(truncate),
        ]

        if let options = options {
            params["options"] = .object(options)
        }

        return try await fetch(.post, "/api/embed", params: params)
    }

    /// Generates embeddings from a model for multiple input texts.
    ///
    /// This method supports batch processing of multiple texts in a single API call,
    /// which is more efficient than making multiple individual calls.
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
    )
        async throws -> EmbedResponse
    {
        var params: [String: Value] = [
            "model": .string(model.rawValue),
            "input": .array(inputs.map { .string($0) }),
            "truncate": .bool(truncate),
        ]

        if let options = options {
            params["options"] = .object(options)
        }

        return try await fetch(.post, "/api/embed", params: params)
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
            public let inputTokens: Int

            /// The tokens generated internally for scoring.
            ///
            /// This count includes prefix preparation and retries.
            /// It may exceed the question count,
            /// and it is not the length of the JSON response.
            public let outputTokens: Int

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
        public let model: Model.ID

        /// The answers, keyed by the question names in the request.
        public let answers: [String: SystemOne.Answer]

        /// The token usage for the request.
        public let usage: Usage

        /// Creates a System One response object.
        ///
        /// - Parameters:
        ///   - model: The model used for the request.
        ///   - answers: The answers, keyed by the question names in the request.
        ///   - usage: The token usage for the request.
        public init(model: Model.ID, answers: [String: SystemOne.Answer], usage: Usage) {
            self.model = model
            self.answers = answers
            self.usage = usage
        }
    }

    /// Answers choice, yes/no, and scoring questions about a state with a System One model.
    ///
    /// System One requires Ollama v0.35.0 or later,
    /// or v0.40.5 or later for cloud models.
    /// It returns one JSON response.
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
        questions: [String: SystemOne.Question],
        images: [Data]? = nil,
        keepAlive: KeepAlive = .default
    ) async throws -> SystemOneResponse {
        var params: [String: Value] = [
            "model": .string(model.rawValue),
            "state": try Value(state),
            "questions": try Value(questions),
        ]

        if let images {
            params["images"] = .array(images.map { .string($0.base64EncodedString()) })
        }

        if let keepAliveValue = keepAlive.value {
            params["keep_alive"] = keepAliveValue
        }

        return try await fetch(.post, "/v1/systemone", params: params)
    }
}

// MARK: - List Models

extension Client {
    /// Represents a response containing information about available models.
    public struct ListModelsResponse: Codable, Sendable {
        /// Represents a model.
        public struct Model: Codable, Sendable {
            /// The name of the model.
            public let name: String
            /// The date and time the model was modified.
            public let modifiedAt: String
            /// The size of the model.
            public let size: Int64
            /// The digest of the model.
            public let digest: String
            /// The details of the model.
            public let details: Ollama.Model.Details
            /// The capabilities of the model (e.g., `"completion"`, `"tools"`),
            /// or `nil` if the server did not report them.
            public let capabilities: Set<Ollama.Model.Capability>?

            private enum CodingKeys: String, CodingKey {
                case name
                case modifiedAt = "modified_at"
                case size
                case digest
                case details
                case capabilities
            }

            /// Creates a model object.
            /// - Parameters:
            ///   - name: The name of the model.
            ///   - modifiedAt: The date and time the model was modified.
            ///   - size: The size of the model.
            ///   - digest: The digest of the model.
            ///   - details: The details of the model.
            ///   - capabilities: The capabilities of the model.
            public init(
                name: String,
                modifiedAt: String,
                size: Int64,
                digest: String,
                details: Ollama.Model.Details,
                capabilities: Set<Ollama.Model.Capability>? = nil
            ) {
                self.name = name
                self.modifiedAt = modifiedAt
                self.size = size
                self.digest = digest
                self.details = details
                self.capabilities = capabilities
            }
        }

        /// The models in the response.
        public let models: [Model]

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
    public struct ListRunningModelsResponse: Decodable, Sendable {
        /// Represents a running model.
        public struct Model: Decodable, Sendable {
            /// The name of the model.
            public let name: String
            /// The model of the running model.
            public let model: String
            /// The size of the running model.
            public let size: Int64
            /// The digest of the running model.
            public let digest: String
            /// The details of the running model.
            public let details: Ollama.Model.Details
            /// The date and time the running model expires.
            public let expiresAt: String
            /// The size of the running model in VRAM.
            public let sizeVRAM: Int64
            /// The context length the model was loaded with,
            /// or `nil` if the server did not report it.
            public let contextLength: Int?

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
        }

        /// The models in the response.
        public let models: [Model]
    }

    /// Lists models that are currently loaded into memory.
    ///
    /// - Returns: A `ListRunningModelsResponse` containing information about running models.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func listRunningModels() async throws -> ListRunningModelsResponse {
        return try await fetch(.get, "/api/ps")
    }
}

// MARK: - Create Model

extension Client {
    /// Creates a model from an existing model.
    ///
    /// - Parameters:
    ///   - name: The name of the model to create.
    ///   - from: The name of an existing model to create the new model from.
    ///   - system: A system prompt for the new model.
    ///   - template: A prompt template for the new model.
    ///   - parameters: Model parameters, such as `temperature`.
    ///   - messages: Message history to include in the new model.
    /// - Returns: `true` if the model was successfully created, otherwise `false`.
    /// - Throws: An error if the request fails.
    public func createModel(
        name: Model.ID,
        from: String,
        system: String? = nil,
        template: String? = nil,
        parameters: [String: Value]? = nil,
        messages: [Chat.Message]? = nil
    )
        async throws -> Bool
    {
        var params: [String: Value] = [
            "model": .string(name.rawValue),
            "from": .string(from),
            "stream": false,
        ]
        if let system {
            params["system"] = .string(system)
        }
        if let template {
            params["template"] = .string(template)
        }
        if let parameters {
            params["parameters"] = .object(parameters)
        }
        if let messages {
            params["messages"] = try Value(messages)
        }
        return try await fetch(.post, "/api/create", params: params)
    }

    /// Creates a model from a Modelfile.
    ///
    /// - Parameters:
    ///   - name: The name of the model to create.
    ///   - modelfile: The contents of the Modelfile.
    ///   - path: The path to the Modelfile.
    /// - Returns: `true` if the model was successfully created, otherwise `false`.
    /// - Throws: An error if the request fails.
    @available(
        *, deprecated,
        message:
            "Ollama no longer accepts a Modelfile here. Use createModel(name:from:system:template:parameters:messages:)."
    )
    public func createModel(
        name: Model.ID,
        modelfile: String? = nil,
        path: String? = nil
    )
        async throws -> Bool
    {
        var params: [String: Value] = ["name": .string(name.rawValue)]
        if let modelfile = modelfile {
            params["modelfile"] = .string(modelfile)
        }
        if let path = path {
            params["path"] = .string(path)
        }
        return try await fetch(.post, "/api/create", params: params)
    }
}

// MARK: - Copy Model

extension Client {
    /// Copies a model.
    ///
    /// - Parameters:
    ///   - source: The name of the source model.
    ///   - destination: The name of the destination model.
    /// - Returns: `true` if the model was successfully copied, otherwise `false`.
    /// - Throws: An error if the request fails.
    public func copyModel(source: String, destination: String) async throws -> Bool {
        let params: [String: Value] = [
            "source": .string(source),
            "destination": .string(destination),
        ]
        return try await fetch(.post, "/api/copy", params: params)
    }
}

// MARK: - Delete Model

extension Client {
    /// Deletes a model and its data.
    ///
    /// - Parameter id: The name of the model to delete.
    /// - Returns: `true` if the model was successfully deleted, otherwise `false`.
    /// - Throws: An error if the operation fails.
    public func deleteModel(_ id: Model.ID) async throws -> Bool {
        return try await fetch(.delete, "/api/delete", params: ["name": .string(id.rawValue)])
    }
}

// MARK: - Pull Model

extension Client {
    /// Downloads a model from the Ollama library.
    ///
    /// - Parameters:
    ///   - id: The name of the model to pull.
    ///   - insecure: If true, allows insecure connections to the library. Only use this if you are pulling from your own library during development.
    /// - Returns: `true` if the model was successfully pulled, otherwise `false`.
    /// - Throws: An error if the operation fails.
    ///
    /// - Note: Cancelled pulls are resumed from where they left off, and multiple calls will share the same download progress.
    public func pullModel(
        _ id: Model.ID,
        insecure: Bool = false
    )
        async throws -> Bool
    {
        let params: [String: Value] = [
            "name": .string(id.rawValue),
            "insecure": .bool(insecure),
            "stream": false,
        ]
        return try await fetch(.post, "/api/pull", params: params)
    }
}

// MARK: - Push Model

extension Client {
    /// Uploads a model to a model library.
    ///
    /// - Parameters:
    ///   - id: The name of the model to push in the form of "namespace/model:tag".
    ///   - insecure: If true, allows insecure connections to the library. Only use this if you are pushing to your library during development.
    /// - Returns: `true` if the model was successfully pushed, otherwise `false`.
    /// - Throws: An error if the operation fails.
    ///
    /// - Note: Requires registering for ollama.ai and adding a public key first.
    public func pushModel(
        _ id: Model.ID,
        insecure: Bool = false
    )
        async throws -> Bool
    {
        let params: [String: Value] = [
            "name": .string(id.rawValue),
            "insecure": .bool(insecure),
            "stream": false,
        ]
        return try await fetch(.post, "/api/push", params: params)
    }
}

// MARK: - Show Model

extension Client {
    /// A response containing information about a model.
    public struct ShowModelResponse: Codable, Sendable {
        /// The contents of the Modelfile for the model.
        public let modelfile: String

        /// The model parameters.
        public let parameters: String?

        /// The prompt template used by the model.
        public let template: String

        /// Detailed information about the model.
        public let details: Model.Details

        /// Additional model information.
        public let info: [String: Value]

        /// Model capabilities (e.g., `"completion"`, `"vision"`).
        public let capabilities: Set<Model.Capability>

        private enum CodingKeys: String, CodingKey {
            case modelfile
            case parameters
            case template
            case details
            case info = "model_info"
            case capabilities
        }

        /// Creates a show model response object.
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
    }

    /// Shows information about a model.
    ///
    /// - Parameter id: The identifier of the model to show information for.
    /// - Returns: A `ShowModelResponse` containing details about the model.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func showModel(_ id: Model.ID) async throws -> ShowModelResponse {
        let params: [String: Value] = [
            "name": .string(id.rawValue)
        ]

        return try await fetch(.post, "/api/show", params: params)
    }
}

// MARK: - Get Ollama Version
extension Client {
    /// A response containing the version of the Ollama server.
    public struct VersionResponse: Decodable, Sendable {
        /// The Ollama version.
        public let version: String
    }

    /// Get the running version of the Ollama server.
    ///
    /// - Returns: A `VersionResponse` containing the ollama version.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func version() async throws -> VersionResponse {
        return try await fetch(.get, "/api/version")
    }
}
