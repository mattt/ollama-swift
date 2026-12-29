import Foundation

// Ollama sends a date as an RFC 3339 string, and a duration as an integer number of nanoseconds.
//
// The compiler uses these functions instead of the generic ones
// in each `Codable` conformance of this module that it synthesizes.
// The formats thus do not depend on the strategies of a `JSONDecoder` or a `JSONEncoder`,
// so an app can also encode and decode the types itself.

extension KeyedDecodingContainer {
    func decode(_ type: Date.Type, forKey key: Key) throws -> Date {
        let string = try? decode(String.self, forKey: key)
        if let date = string.flatMap(Date.init(rfc3339:)) {
            return date
        }
        do {
            // A property list, or JSON from an earlier version of this package,
            // can contain a date in the format of the decoder's strategy.
            return try decode(AnyDate.self, forKey: key).date
        } catch {
            guard let string else { throw error }
            throw DecodingError.dataCorruptedError(
                forKey: key, in: self, debugDescription: "Invalid date: \(string)")
        }
    }

    func decodeIfPresent(_ type: Date.Type, forKey key: Key) throws -> Date? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        return try decode(Date.self, forKey: key)
    }

    func decodeIfPresent(_ type: Duration.Type, forKey key: Key) throws -> Duration? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        if let nanoseconds = try? decode(Int64.self, forKey: key) {
            return .nanoseconds(nanoseconds)
        }
        let value = try decode(Double.self, forKey: key)
        guard let nanoseconds = Int64(exactly: value.rounded()) else {
            throw DecodingError.dataCorruptedError(
                forKey: key, in: self, debugDescription: "Invalid duration: \(value)")
        }
        return .nanoseconds(nanoseconds)
    }
}

extension KeyedEncodingContainer {
    mutating func encode(_ value: Date, forKey key: Key) throws {
        guard let string = value.rfc3339 else {
            throw EncodingError.invalidValue(
                value,
                .init(
                    codingPath: codingPath + [key],
                    debugDescription: "The year of the date does not have four digits."))
        }
        try encode(string, forKey: key)
    }

    mutating func encodeIfPresent(_ value: Date?, forKey key: Key) throws {
        guard let value else { return }
        try encode(value, forKey: key)
    }

    mutating func encodeIfPresent(_ value: Duration?, forKey key: Key) throws {
        guard let value else { return }
        guard let nanoseconds = value.nanoseconds else {
            throw EncodingError.invalidValue(
                value,
                .init(
                    codingPath: codingPath + [key],
                    debugDescription: "The duration has too many nanoseconds for 64 bits."))
        }
        try encode(nanoseconds, forKey: key)
    }
}

extension Duration {
    /// The number of whole nanoseconds, or `nil` if the number needs more than 64 bits.
    ///
    /// The property `components` stops the program for more seconds than 64 bits can represent.
    var nanoseconds: Int64? {
        guard (Duration.nanoseconds(Int64.min)...(.nanoseconds(Int64.max))).contains(self) else { return nil }
        let (seconds, attoseconds) = components
        return seconds * 1_000_000_000 + attoseconds / 1_000_000_000
    }
}

/// A date that uses the strategy of the decoder.
private struct AnyDate: Decodable {
    let date: Date

    init(from decoder: Decoder) throws {
        date = try decoder.singleValueContainer().decode(Date.self)
    }
}
