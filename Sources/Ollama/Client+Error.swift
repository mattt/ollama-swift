import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

extension Client {
    /// An error from the client or from the Ollama server.
    ///
    /// Check ``code-swift.property`` to find the kind of error:
    ///
    /// ```swift
    /// do {
    ///     let response = try await client.showModel("llama3.2")
    /// } catch let error as Client.Error where error.statusCode == 404 {
    ///     print("Pull the model first: \(error.message)")
    /// }
    /// ```
    ///
    /// The client does not wrap transport errors.
    /// When the server is not running, or when the connection fails,
    /// the client throws the `URLError` from `URLSession`.
    /// When the task of a request is cancelled, the client throws a `CancellationError`.
    public struct Error: Swift.Error, Sendable {
        /// The kind of error.
        ///
        /// A later version can add codes, so include a default case when you switch over a code.
        public struct Code: Hashable, Sendable, CustomStringConvertible {
            /// The name of the code.
            public let description: String

            /// The client could not create the request.
            public static let invalidRequest = Code(description: "Invalid request")

            /// The server reported an error,
            /// with an HTTP status or with an error object after the status 200.
            public static let serverError = Code(description: "Server error")

            /// The server sent data that the client could not decode.
            public static let decodingFailed = Code(description: "Decoding failed")

            /// The server closed a stream before it sent the last object.
            ///
            /// The content that arrived before this error is not complete.
            /// If the connection fails, instead of closing, the stream throws a `URLError`.
            public static let incompleteStream = Code(description: "Incomplete stream")

            /// The server sent an empty response, or a response that is not HTTP.
            public static let invalidResponse = Code(description: "Invalid response")
        }

        /// The kind of error.
        public var code: Code

        /// A message that describes the error.
        ///
        /// For a ``Code/serverError``, this is the message from the server.
        public var message: String

        /// The HTTP response, if the server sent one.
        ///
        /// If the error arrived in a stream, the status code of this response is 200,
        /// because the server sends the status before the first object.
        public var response: HTTPURLResponse?

        /// The address where the user can sign in to Ollama, if the server gives it.
        ///
        /// A cloud model requires that the server is signed in.
        /// If it is not, the status code is 401, with or without this address.
        public var signInURL: URL?

        /// The error that caused this error, such as a `DecodingError`.
        public var underlyingError: (any Swift.Error)?

        /// The HTTP status code, if the server sent a response.
        public var statusCode: Int? {
            response?.statusCode
        }

        /// Creates an error.
        ///
        /// - Parameters:
        ///   - code: The kind of error.
        ///   - message: A message that describes the error.
        public init(_ code: Code, message: String) {
            self.code = code
            self.message = message
        }
    }
}

// MARK: - CustomStringConvertible

extension Client.Error: CustomStringConvertible {
    public var description: String {
        if let statusCode {
            return "\(code) (status \(statusCode)): \(message)"
        }
        return "\(code): \(message)"
    }
}

// MARK: - LocalizedError

extension Client.Error: LocalizedError {
    public var errorDescription: String? {
        message
    }
}

// MARK: - Creating errors from responses

extension Client.Error {
    /// The JSON object that the server sends to report an error.
    private struct Body: Decodable {
        /// The message, or `nil` if the object has a different form.
        let message: String?
        let signInURL: URL?

        private enum CodingKeys: String, CodingKey {
            case error
            case signInURL = "signin_url"
        }

        private struct Detail: Decodable {
            let message: String
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if try container.decodeNil(forKey: .error) || (try? container.decode(Bool.self, forKey: .error)) == false {
                message = ""
            } else {
                // Endpoints under `/v1` can send an object instead of a string.
                message =
                    (try? container.decode(String.self, forKey: .error))
                    ?? (try? container.decode(Detail.self, forKey: .error))?.message
            }
            signInURL = (try? container.decodeIfPresent(String.self, forKey: .signInURL))
                .flatMap { $0 }.flatMap(URL.init(string:))
        }
    }

    /// Creates a server error from an error object,
    /// or returns `nil` if the data is not an error object.
    ///
    /// A response with the status 200 is not an error if its error is null, false, or empty.
    init?(errorObject data: Data, response: HTTPURLResponse) {
        // Most responses are not errors, and some of them are large.
        // A JSON text can also contain the key with escape sequences, such as `\u0065rror`.
        guard data.range(of: Data(#""error""#.utf8)) != nil || data.range(of: Data(#"\u00"#.utf8)) != nil,
            let body = try? JSONDecoder().decode(Body.self, from: data)
        else { return nil }

        if body.message?.isEmpty == true {
            guard !(200..<300).contains(response.statusCode) else { return nil }
            self.init(.serverError, message: Self.meaning(of: response))
        } else {
            self.init(.serverError, message: body.message ?? Self.text(of: data))
        }
        self.response = response
        self.signInURL = body.signInURL
    }

    /// Creates a server error from the body of a response with an error status.
    init(body data: Data, response: HTTPURLResponse) {
        if let error = Client.Error(errorObject: data, response: response) {
            self = error
        } else {
            let text = Self.text(of: data)
            self.init(.serverError, message: text.isEmpty ? Self.meaning(of: response) : text)
            self.response = response
        }
    }

    private static func text(of data: Data) -> String {
        String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The meaning of the status of a response.
    private static func meaning(of response: HTTPURLResponse) -> String {
        HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
    }

    /// Creates an error for data that the client could not decode.
    init(decodingError error: any Swift.Error, response: HTTPURLResponse) {
        self.init(
            .decodingFailed, message: "The response has an unexpected format: \(error)")
        self.response = response
        self.underlyingError = error
    }
}
