import Foundation

extension JSONDecoder.DateDecodingStrategy {
    /// A custom date decoding strategy that handles ISO8601 formatted dates with optional fractional seconds.
    ///
    /// The fraction of a second can have any number of digits.
    /// If the string is not a date, the strategy throws a `DecodingError.dataCorruptedError`.
    ///
    /// - Returns: A `DateDecodingStrategy` that can be used with a `JSONDecoder`.
    public static let iso8601WithFractionalSeconds = custom { decoder in
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)

        guard let date = Date(rfc3339: string) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Invalid date: \(string)")
        }

        return date
    }
}
