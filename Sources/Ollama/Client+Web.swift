// MARK: - Web Search

extension Client {
    /// The results of a web search.
    public struct WebSearchResponse: Hashable, Codable, Sendable {
        /// A web page that matches the query.
        public struct Result: Hashable, Codable, Sendable {
            /// The title of the web page.
            public var title: String

            /// The URL of the web page.
            public var url: String

            /// The part of the web page that matches the query.
            public var content: String

            /// Creates a search result.
            ///
            /// - Parameters:
            ///   - title: The title of the web page.
            ///   - url: The URL of the web page.
            ///   - content: The part of the web page that matches the query.
            public init(title: String, url: String, content: String) {
                self.title = title
                self.url = url
                self.content = content
            }
        }

        /// The web pages that match the query.
        public var results: [Result]

        /// Creates a web search response object.
        ///
        /// - Parameter results: The web pages that match the query.
        public init(results: [Result]) {
            self.results = results
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // The value is null if there are no matches.
            guard container.contains(.results) else {
                throw DecodingError.keyNotFound(
                    CodingKeys.results,
                    .init(codingPath: container.codingPath, debugDescription: "No results"))
            }
            results = try container.decodeIfPresent([Result].self, forKey: .results) ?? []
        }
    }

    /// Searches the web.
    ///
    /// The server at `https://ollama.com` provides this function, and it requires an API key.
    /// See ``init(session:host:userAgent:headers:)``.
    ///
    /// - Parameters:
    ///   - query: The text to search for.
    ///   - maxResults: The maximum number of results, from 1 to 10.
    ///     Defaults to `nil`, which uses the default of the server.
    /// - Returns: A `WebSearchResponse` containing the results.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func webSearch(
        _ query: String,
        maxResults: Int? = nil
    ) async throws -> WebSearchResponse {
        var params: Value.Object = ["query": .string(query)]
        params["max_results"] = maxResults.map { .int($0) }
        return try await fetch(.post, "/api/web_search", params: params)
    }
}

// MARK: - Web Fetch

extension Client {
    /// The content of a web page.
    public struct WebFetchResponse: Hashable, Codable, Sendable {
        /// The title of the web page.
        public var title: String

        /// The text of the web page.
        public var content: String

        /// The links on the web page, if any.
        public var links: [String]?

        /// Creates a web fetch response object.
        ///
        /// - Parameters:
        ///   - title: The title of the web page.
        ///   - content: The text of the web page.
        public init(title: String, content: String) {
            self.title = title
            self.content = content
        }
    }

    /// Gets the content of a web page.
    ///
    /// The server at `https://ollama.com` provides this function, and it requires an API key.
    /// See ``init(session:host:userAgent:headers:)``.
    ///
    /// - Parameter url: The URL of the web page.
    /// - Returns: A `WebFetchResponse` containing the content of the web page.
    /// - Throws: An error if the request fails or the response cannot be decoded.
    public func webFetch(_ url: String) async throws -> WebFetchResponse {
        try await fetch(.post, "/api/web_fetch", params: ["url": .string(url)])
    }
}
