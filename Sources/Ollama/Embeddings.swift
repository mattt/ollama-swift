import Foundation

public struct Embeddings: RawRepresentable, Hashable, Sendable {
    public let rawValue: [[Double]]

    public init(rawValue: [[Double]]) {
        self.rawValue = rawValue
    }
}

// MARK: - ExpressibleByArrayLiteral

extension Embeddings: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: [Double]...) {
        self.init(rawValue: elements)
    }
}

// MARK: - Codable

extension Embeddings: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        rawValue = try container.decode([[Double]].self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
