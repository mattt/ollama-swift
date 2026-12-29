#if canImport(CryptoKit)
    import CryptoKit
    import Foundation

    // MARK: - Blobs

    extension Client {
        /// Returns whether the server has a file.
        ///
        /// - Parameter digest: The SHA-256 digest of the file, such as `sha256:29fdb9…`.
        /// - Returns: `true` if the server has the file.
        /// - Throws: An error if the request fails.
        public func blobExists(_ digest: String) async throws -> Bool {
            do {
                try await send(createRequest(.head, "/api/blobs/\(digest)"))
                return true
            } catch let error as Error where error.statusCode == 404 {
                return false
            }
        }

        /// Uploads data to the server, for use in ``CreateModelRequest/files``.
        ///
        /// If the server has the data, the client does not send it again.
        ///
        /// - Parameter data: The content of the file.
        /// - Returns: The SHA-256 digest of the data, such as `sha256:29fdb9…`.
        /// - Throws: An error if the request fails.
        @discardableResult
        public func uploadBlob(_ data: Data) async throws -> String {
            try await uploadBlob {
                Self.digest(SHA256.hash(data: data))
            } load: { session, request, delegate in
                try await session.upload(for: request, from: data, delegate: delegate)
            }
        }

        /// Uploads a file to the server, for use in ``CreateModelRequest/files``.
        ///
        /// The client does not load the complete file into memory.
        /// If the server has the file, the client does not send it again.
        ///
        /// The file must not change during this call, because the client reads it once for the digest
        /// and once for the upload. The server refuses content that does not have the digest.
        ///
        /// - Parameter url: The URL of a local file.
        /// - Returns: The SHA-256 digest of the file, such as `sha256:29fdb9…`.
        /// - Throws: An error if the client cannot read the file, or if the request fails.
        @discardableResult
        public func uploadBlob(contentsOf url: URL) async throws -> String {
            try await uploadBlob {
                try await Self.digest(contentsOf: url)
            } load: { session, request, delegate in
                try await session.upload(for: request, fromFile: url, delegate: delegate)
            }
        }

        /// Uploads content if the server does not have it.
        ///
        /// - Parameters:
        ///   - calculateDigest: Reads the content and returns its digest.
        ///   - load: The function of the session that sends the content.
        /// - Returns: The digest of the content.
        private func uploadBlob(
            calculateDigest: () async throws -> String,
            load: (URLSession, URLRequest, any URLSessionTaskDelegate) async throws -> (Data, URLResponse)
        ) async throws -> String {
            // The digest of large content takes time.
            try Task.checkCancellation()
            let digest = try await calculateDigest()
            if try await !blobExists(digest) {
                var request = try createRequest(.post, "/api/blobs/\(digest)")
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                try await send(request, load: load)
            }
            return digest
        }

        private static func digest(_ digest: SHA256.Digest) -> String {
            "sha256:" + digest.map { byte in
                let digits = String(byte, radix: 16)
                return digits.count == 1 ? "0\(digits)" : digits
            }.joined()
        }

        private nonisolated static func digest(contentsOf url: URL) async throws -> String {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }

            var hash = SHA256()
            // Without a pool, the data of each read stays in memory until the loop ends.
            while try autoreleasepool(invoking: {
                guard let data = try file.read(upToCount: 1 << 20), !data.isEmpty else { return false }
                hash.update(data: data)
                return true
            }) {
                try Task.checkCancellation()
            }
            return digest(hash.finalize())
        }
    }
#endif
