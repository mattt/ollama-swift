import Foundation
import Testing

@testable import Ollama

@Suite(.timeLimit(.minutes(1)))
struct BlobTests {
    private static let content = Data("GGUF".utf8)
    // printf GGUF | shasum -a 256
    private static let digest = "sha256:b83633aa785344791618f2fddf131b010ea04912a60430760b070bad293f65bd"

    /// The responses of server/routes.go:2268-2317.
    private func server(hasBlob: Bool, status: Int = 201) -> StubServer {
        StubServer { request in
            if request.method == "HEAD" {
                return .init(status: hasBlob ? 200 : 404)
            }
            return status == 201
                ? .init(status: 201)
                : .json(#"{"error":"digest mismatch, expected \"a\", got \"b\""}"#, status: status)
        }
    }

    @Test(arguments: [true, false])
    func exists(hasBlob: Bool) async throws {
        let server = server(hasBlob: hasBlob)

        #expect(try await server.client().blobExists(Self.digest) == hasBlob)
        #expect(try server.request().method == "HEAD")
        #expect(try server.request().path == "/api/blobs/\(Self.digest)")
    }

    @Test
    func existsThrowsOtherErrors() async throws {
        let server = StubServer(.init(status: 400))

        let error = await #expect(throws: Client.Error.self) {
            try await server.client().blobExists("invalid")
        }
        #expect(error?.statusCode == 400)
    }

    @Test
    func uploadsData() async throws {
        let server = server(hasBlob: false)

        #expect(try await server.client().uploadBlob(Self.content) == Self.digest)
        #expect(server.requests.map(\.method) == ["HEAD", "POST"])
        let request = try #require(server.requests.last)
        #expect(request.path == "/api/blobs/\(Self.digest)")
        #expect(request.body == Self.content)
        #expect(request.headers["Content-Type"] == "application/octet-stream")
    }

    @Test
    func uploadsFile() async throws {
        // The file is larger than one read.
        let content = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0) })
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try content.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let server = server(hasBlob: false)
        let digest = try await server.client().uploadBlob(contentsOf: url)

        #expect(server.requests.last?.path == "/api/blobs/\(digest)")
        #expect(server.requests.last?.body == content)
        #expect(try await self.server(hasBlob: true).client().uploadBlob(content) == digest)
    }

    @Test("The client does not load the complete file into memory")
    func readsFileInParts() async throws {
        let size = 1 << 29
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        // The file has no content, so it needs no space on the disk.
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(size))
        try file.close()

        let peak = Self.peakMemory()
        // head -c 536870912 /dev/zero | shasum -a 256
        #expect(
            try await server(hasBlob: true).client().uploadBlob(contentsOf: url)
                == "sha256:9acca8e8c22201155389f65abbf6bc9723edc7384ead80503839f49dcc56d767")
        // Other tests that run at the same time also use memory.
        #expect(Self.peakMemory() - peak < size / 2)
    }

    /// The largest amount of memory that this process has used, in bytes.
    private static func peakMemory() -> Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return usage.ru_maxrss
    }

    @Test
    func doesNotUploadAgain() async throws {
        let server = server(hasBlob: true)

        #expect(try await server.client().uploadBlob(Self.content) == Self.digest)
        #expect(try server.request().method == "HEAD")
    }

    @Test
    func throwsErrorOfUpload() async throws {
        let server = server(hasBlob: false, status: 400)

        let error = await #expect(throws: Client.Error.self) {
            try await server.client().uploadBlob(Self.content)
        }
        #expect(error?.message == #"digest mismatch, expected "a", got "b""#)
    }
}
