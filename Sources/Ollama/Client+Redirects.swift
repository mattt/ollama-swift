import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

// MARK: - Redirects

extension Client {
    /// The delegate of each task, which decides what a redirected request sends to its new address.
    ///
    /// `URLSession` removes `Authorization` from each redirected request,
    /// but it sends all other headers and the body to any origin.
    final class TaskDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        /// The headers that only the origin of the first request receives, with the values that the client sends.
        private let headers: [String: String]

        /// The number of parts in the path of the host, which come before the endpoint of each request.
        private let hostPathCount: Int

        /// Creates the delegate for the requests of a client.
        ///
        /// - Parameters:
        ///   - headers: The additional headers of the client.
        ///   - host: The host URL of the client.
        init(headers: [String: String], host: URL) {
            var headers = headers
            for (name, value) in headers where name.lowercased() == "cache-control" {
                headers[name] = URLRequest.addingNoStore(to: value)
            }
            self.headers = headers
            self.hostPathCount = Self.pathComponents(of: host).count
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            let origin = task.originalRequest?.url
            let request = prepare(request, from: origin)
            let answer: @Sendable (URLRequest?) -> Void = { [self] request in
                let request = request.map { prepare($0, from: origin) }
                completionHandler(
                    request.flatMap {
                        Self.canFollow($0, from: origin) && hasSamePurpose($0, as: task) ? $0 : nil
                    })
            }

            // If a task has a delegate with this method, the session does not ask its own delegate.
            // That delegate can have the method without a conformance to `URLSessionTaskDelegate`.
            if let ask = (session.delegate as AnyObject?)?
                .urlSession(_:task:willPerformHTTPRedirection:newRequest:completionHandler:)
            {
                ask(session, task, response, request, answer)
            } else {
                answer(request)
            }
        }

        /// Returns a redirected request without the headers that its new address must not receive.
        ///
        /// The result skips the URL cache, also if the request lost its `Cache-Control` field.
        ///
        /// - Parameters:
        ///   - request: The request that the session proposes.
        ///   - origin: The URL of the first request.
        func prepare(_ request: URLRequest, from origin: URL?) -> URLRequest {
            var request = request
            if !Self.haveSameOrigin(origin, request.url) {
                for (name, value) in headers where request.value(forHTTPHeaderField: name) == value {
                    request.setValue(nil, forHTTPHeaderField: name)
                }
            }
            request.skipCache()
            return request
        }

        /// Whether the client sends a redirected request.
        ///
        /// Another origin does not receive a body, which can contain a prompt or a file.
        /// It also cannot answer a HEAD request, which asks if the server has the file of an upload.
        static func canFollow(_ request: URLRequest, from origin: URL?) -> Bool {
            // The body of an upload is not a property of its request, so check the method.
            request.httpMethod == "GET"
                || haveSameOrigin(origin, request.url) || isUpgrade(from: origin, to: request.url)
        }

        /// Whether a redirected request does the work of the first request.
        ///
        /// A server can redirect a request to a different page, such as a sign-in page, with the status 200.
        /// For a copy, a deletion, an upload, and the check for a file, the status can be the only sign of success,
        /// so the client follows a redirect only to the same endpoint, such as `/api/delete`.
        /// The part of the path before the endpoint can be different, because a proxy can add a base path.
        private func hasSamePurpose(_ request: URLRequest, as task: URLSessionTask) -> Bool {
            guard let first = task.originalRequest,
                first.url?.lastPathComponent == "copy" || first.httpMethod == "DELETE"
                    || first.httpMethod == "HEAD" || task is URLSessionUploadTask
            else { return true }
            let endpoint = Self.pathComponents(of: first.url).dropFirst(hostPathCount)
            return request.httpMethod == first.httpMethod
                && Self.pathComponents(of: request.url).suffix(endpoint.count).elementsEqual(endpoint)
        }

        /// The parts of the path of a URL, such as `api` and `delete`.
        private static func pathComponents(of url: URL?) -> [String] {
            // A part can contain an escaped slash, so remove the escape sequences last.
            (url?.path(percentEncoded: true) ?? "").split(separator: "/").map {
                $0.removingPercentEncoding ?? String($0)
            }
        }

        /// Whether two URLs have the same scheme, host, and port.
        private static func haveSameOrigin(_ first: URL?, _ second: URL?) -> Bool {
            guard let first = Origin(first), let second = Origin(second) else { return false }
            return first == second
        }

        /// Whether a redirect changes only `http` to `https`, as many proxies do.
        private static func isUpgrade(from first: URL?, to second: URL?) -> Bool {
            guard let first = Origin(first), let second = Origin(second) else { return false }
            return first.host == second.host && (first.scheme, first.port) == ("http", 80)
                && (second.scheme, second.port) == ("https", 443)
        }

        private struct Origin: Equatable {
            let scheme: String
            let host: String
            let port: Int

            init?(_ url: URL?) {
                guard let scheme = url?.scheme?.lowercased(), let host = url?.host?.lowercased() else {
                    return nil
                }
                self.scheme = scheme
                self.host = host
                self.port = url?.port ?? (scheme == "https" ? 443 : 80)
            }
        }
    }
}

// MARK: - URL Cache

extension URLRequest {
    /// Prevents that the session reads or writes its URL cache.
    ///
    /// The header prevents the storage of the request, the response, and a permanent redirect.
    /// The policy prevents the use and the update of an existing entry.
    mutating func skipCache() {
        let name = "Cache-Control"
        setValue(Self.addingNoStore(to: value(forHTTPHeaderField: name)), forHTTPHeaderField: name)
        cachePolicy = .reloadIgnoringLocalCacheData
    }

    /// Returns the value of a `Cache-Control` field with the directive `no-store`.
    ///
    /// - Parameter value: The value of the field, or `nil` if the request does not have the field.
    static func addingNoStore(to value: String?) -> String {
        guard let value, !value.trimmingCharacters(in: .whitespaces).isEmpty else { return "no-store" }

        // A text in quotation marks is the argument of a directive, as in `private="no-store"`.
        let directives = value.replacingOccurrences(
            of: #""(\\.|[^"\\])*("|$)"#, with: "\"\"", options: .regularExpression)
        let hasDirective = directives.split(separator: ",").contains {
            $0.trimmingCharacters(in: .whitespaces).lowercased() == "no-store"
        }
        return hasDirective ? value : "no-store, \(value)"
    }
}
