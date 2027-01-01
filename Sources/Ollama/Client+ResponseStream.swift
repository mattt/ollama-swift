import class Foundation.NSLock

extension Client {
    /// The objects of a response, in the order that the server sends them.
    ///
    /// The client sends the request when you call the function that returns the stream.
    /// Read the objects with a loop:
    ///
    /// ```swift
    /// let stream = client.generateStream(model: "qwen3.5:4b", prompt: "Tell me a story.", think: false)
    /// for try await chunk in stream {
    ///     print(chunk.response, terminator: "")
    ///     if isStopped { break }
    /// }
    /// ```
    ///
    /// The client stops the request when you leave the loop, when the task of the loop is cancelled,
    /// or when you release a stream that you did not read.
    /// You can thus read a stream only one time:
    /// a second loop, or a loop after `first(where:)`, throws a `CancellationError`,
    /// also if the stream is complete.
    /// To read a stream in parts, use one iterator from ``makeAsyncIterator()``.
    ///
    /// If the task is cancelled before the loop ends, the loop throws a `CancellationError`.
    public struct ResponseStream<Element: Sendable>: Sendable {
        /// The function that a stream uses to give its objects to the reader.
        public typealias Continuation = AsyncThrowingStream<Element, any Swift.Error>.Continuation

        private let stream: AsyncThrowingStream<Element, any Swift.Error>
        private let continuation: Continuation
        private let admission = Admission()

        /// Creates a stream that does not come from a server, for example for a test.
        ///
        /// ```swift
        /// let stream = Client.ResponseStream { continuation in
        ///     continuation.yield(Client.ProgressResponse(status: "pulling manifest"))
        ///     continuation.yield(Client.ProgressResponse(status: "success"))
        ///     continuation.finish()
        /// }
        /// ```
        ///
        /// - Parameter build: A function that gives the objects of the stream to a continuation.
        ///   The stream calls this function one time, before the initializer returns.
        public init(_ build: (Continuation) -> Void) {
            (stream, continuation) = AsyncThrowingStream.makeStream()
            build(continuation)
        }

        /// Gives a stream, and each copy of it, to only one reader.
        ///
        /// The buffer of a stream can contain objects after its first reader stops,
        /// so the end of the stream is not sufficient to stop a second reader.
        private final class Admission: @unchecked Sendable {
            private let lock = NSLock()
            // The lock protects this property.
            private var hasReader = false

            /// Returns whether the caller is the first one.
            func enter() -> Bool {
                lock.withLock {
                    defer { hasReader = true }
                    return !hasReader
                }
            }
        }
    }
}

// MARK: - AsyncSequence

extension Client.ResponseStream: AsyncSequence {
    public struct AsyncIterator: AsyncIteratorProtocol {
        /// Ends the stream when the program releases the iterator.
        ///
        /// An `AsyncThrowingStream` continues after a loop ends if a variable contains the stream.
        /// The server then continues to generate a response that no one reads.
        private final class Reader: Sendable {
            let continuation: Continuation

            init(continuation: Continuation) {
                self.continuation = continuation
            }

            deinit {
                // This has no effect if the stream ended before.
                continuation.finish(throwing: CancellationError())
            }
        }

        private var base: AsyncThrowingStream<Element, any Swift.Error>.AsyncIterator
        /// The reader, or `nil` if the stream has a different one.
        private let reader: Reader?

        fileprivate init(_ stream: Client.ResponseStream<Element>) {
            self.base = stream.stream.makeAsyncIterator()
            self.reader = stream.admission.enter() ? Reader(continuation: stream.continuation) : nil
        }

        private func checkReader() throws {
            guard reader != nil else { throw CancellationError() }
            // An `AsyncThrowingStream` gives the objects in its buffer after a cancellation,
            // and then it can end without an error.
            try Task.checkCancellation()
        }

        public mutating func next() async throws -> Element? {
            try checkReader()
            let element = try await base.next()
            if element == nil { try Task.checkCancellation() }
            return element
        }

        @available(macOS 15, macCatalyst 18, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
        public mutating func next(
            isolation actor: isolated (any Actor)?
        ) async throws -> Element? {
            try checkReader()
            let element = try await base.next(isolation: actor)
            if element == nil { try Task.checkCancellation() }
            return element
        }
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(self)
    }
}
