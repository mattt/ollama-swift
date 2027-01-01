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
    ///     let response = try await client.showModel("qwen3.5:4b")
    /// } catch let error as Client.Error where error.statusCode == 404 {
    ///     print("Pull the model first: \(error.message)")
    /// }
    /// ```
    ///
    /// The client does not wrap transport errors.
    /// When the server is not running, or when the connection fails,
    /// the client throws the `URLError` from `URLSession`.
    /// When the task of a request is cancelled, the client throws a `CancellationError`.
    ///
    /// If the server repeats a key from ``Client/headers`` or from the headers of the session in its response,
    /// the text of the error contains `<redacted>` in its place.
    /// The client finds a key by the end of the name of its header or cookie,
    /// such as `Authorization`, `X-API-Key`, or `session`.
    /// The key is then the complete value, or the text after the name of a scheme, such as `Bearer`.
    /// If the key has fewer than eight characters, the client replaces it only as a complete word,
    /// and it ignores a key with fewer than four characters.
    /// In other headers and cookies, a key is a text of 16 or more characters
    /// that has letters and digits, but no separator, such as a space or a colon.
    /// Headers that describe a request, such as `Accept` and `User-Agent`, have no keys.
    /// The properties ``response`` and ``signInURL`` contain what the server sent.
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
            ///
            /// This is also the code if the client does not follow a redirect, see ``Client``.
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
            self.init(.serverError, message: Self.redirectMessage(for: response) ?? Self.meaning(of: response))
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
            self.init(
                .serverError,
                message: Self.redirectMessage(for: response) ?? (text.isEmpty ? Self.meaning(of: response) : text))
            self.response = response
        }
    }

    private static func text(of data: Data) -> String {
        String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The message for a redirect that the client did not follow, or `nil` for another response.
    private static func redirectMessage(for response: HTTPURLResponse) -> String? {
        guard (300..<400).contains(response.statusCode),
            let location = response.value(forHTTPHeaderField: "Location"),
            let url = URL(string: location, relativeTo: response.url),
            var address = URLComponents(url: url, resolvingAgainstBaseURL: true)
        else { return nil }

        // These parts can contain a password or a key.
        (address.user, address.password, address.query, address.fragment) = (nil, nil, nil, nil)
        return address.string.map { "The client did not follow a redirect to \($0)." }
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

// MARK: - Removing keys

extension Client {
    /// The texts that an error must not repeat.
    ///
    /// Most values are ordinary text that an error can contain, such as `1` or `application/json`,
    /// so the result has only the values that are keys.
    static func secrets(in headers: [String: String]) -> [String] {
        headers.flatMap { name, value -> [String] in
            guard name.lowercased() == "cookie" else { return secrets(name: name, value: value) }
            // Each cookie has its own name.
            return value.split(separator: ";").flatMap { cookie in
                guard let sign = cookie.firstIndex(of: "=") else { return secrets(name: name, value: String(cookie)) }
                let value = String(cookie[sign...].dropFirst())
                // A server can decode the escape sequences of a cookie.
                return Set([value, value.removingPercentEncoding ?? value]).flatMap {
                    secrets(name: String(cookie[..<sign]), value: $0, isCookie: true)
                }
            }
        }
    }

    /// The ends of the names of headers and cookies that have a key or a password as their value.
    ///
    /// The name `X-Session-Enabled` does not have such an end, so its value is ordinary text.
    private static let credentialNames = [
        "accesscode", "auth", "authcode", "authentication", "authorization", "bearer", "cookie", "credential",
        "credentials", "jwt", "key", "passcode", "passphrase", "passwd", "password", "secret", "sessid", "session",
        "sessionid", "signature", "token",
    ]

    /// The last words of such names that can also be the end of an ordinary name,
    /// as `sid` is the end of `X-Class-ID` without its hyphens.
    private static let credentialWords: Set = ["otp", "pass", "pin", "psk", "pwd", "sess", "sid", "sig"]

    /// The ends of the names of headers that describe a request, and whose values can be long.
    private static let descriptionNames = [
        "agent", "correlationid", "host", "model", "origin", "referer", "requestid", "traceid", "traceparent",
        "version",
    ]

    /// Values that are not a key, also if the name is that of a credential, as in `X-Skip-Auth: true`.
    ///
    /// Many programs use the key `ollama` for a local server, which ignores it.
    private static let ordinaryValues: Set = ["basic", "bearer", "false", "none", "null", "ollama", "token", "true"]

    /// Returns the keys in the value of a header or a cookie.
    private static func secrets(name: String, value: String, isCookie: Bool = false) -> [String] {
        // The server receives a value without the spaces at its ends.
        let value = value.trimmingCharacters(in: CharacterSet(charactersIn: " \t\""))
        let keys = value.split { $0.isWhitespace || ",;:=&\"'".contains($0) }.map(String.init)
            .filter { $0.count >= 16 && $0.contains(where: \.isLetter) && $0.contains(where: \.isNumber) }

        // A name can end with a number, as in `X-API-Key-2`.
        let words = name.lowercased().split { !$0.isLetter }.map(String.init)
        let name = words.joined()
        guard credentialNames.contains(where: name.hasSuffix) || credentialWords.contains(words.last ?? "") else {
            let isDescription =
                descriptionNames.contains(where: name.hasSuffix)
                || name.hasPrefix("accept") || name.hasPrefix("content")
            return isDescription && !isCookie ? [] : keys
        }
        // `Authorization` has the name of a scheme before the key.
        let credentials = value.drop { !$0.isWhitespace }.trimmingCharacters(in: .whitespaces)
        let key = credentials.isEmpty ? value : credentials
        // A key with fewer than four characters protects nothing, but it can be a part of any text.
        guard key.count >= 4, !ordinaryValues.contains(key.lowercased()) else { return keys }
        return keys + [value, key]
    }
}

extension Client.Error {
    /// Returns the error with `<redacted>` in place of each of the given texts.
    func redacting(_ secrets: [String]) -> Client.Error {
        guard !secrets.isEmpty else { return self }

        // A secret can be a part of another one, so search for the longest one first.
        let pattern = secrets.sorted { $0.count > $1.count }.map(Self.pattern).joined(separator: "|")
        let expression = try? NSRegularExpression(pattern: pattern)
        func redact(_ text: String) -> String {
            guard let expression else { return "<redacted>" }
            return expression.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "<redacted>")
        }

        var error = self
        error.message = redact(message)
        if let underlyingError {
            let description = "\(underlyingError)"
            let redacted = redact(description)
            if redacted != description {
                error.underlyingError = DecodingError.dataCorrupted(
                    .init(codingPath: [], debugDescription: redacted))
            }
        }
        return error
    }

    /// Returns a regular expression that finds a text.
    ///
    /// Each character that is not a letter or a digit can have the form that it has in JSON,
    /// in a URL, or in HTML.
    /// A short text can also be a part of an ordinary word, such as `test` in `latest`,
    /// so the expression finds only complete words for it.
    private static func pattern(for text: String) -> String {
        let pattern = text.unicodeScalars.map { scalar in
            let character = String(scalar)
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) { return character }
            let literal = NSRegularExpression.escapedPattern(for: character)
            let json = String(format: "%04x", scalar.value)
            let url = character.utf8.map { String(format: "%%%02x", $0) }.joined()
            return #"(?:\\?\#(literal)|(?i:\\u\#(json)|\#(url))|&#?\w{1,8};)"#
        }.joined()
        guard text.count < 8 else { return pattern }

        // The letters of an escape sequence, such as `\n` or `%20`, are not a part of the word after it.
        let escape = #"(?<=\\[bfnrt]|\\u[0-9A-Fa-f]{4}|%[0-9A-Fa-f]{2})"#
        let start = #"(?<![\p{L}\p{N}])(?<![\p{L}\p{N}][._-])"#
        return #"(?:\#(escape)|\#(start))\#(pattern)(?![\p{L}\p{N}]|[._-][\p{L}\p{N}])"#
    }
}
