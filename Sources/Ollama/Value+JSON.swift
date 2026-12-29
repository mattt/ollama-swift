import struct Foundation.Data

extension Value {
    /// Images as Ollama expects them: base64 text without the prefix of a data URL.
    static func images(_ images: [Data]) -> Value {
        .array(images.map { .string($0.base64EncodedString()) })
    }

    /// The value as JSON text, with the keys of each object in order.
    ///
    /// `JSONEncoder` does not keep the order of keys, and it writes `0.00005` as `5e-05`.
    /// Both can change the text that a model reads.
    ///
    /// - Throws: A ``Client/Error/Code/invalidRequest`` error
    ///   if the value contains a number that JSON cannot represent,
    ///   or if it has more levels than ``maximumDepth``.
    var jsonData: Data {
        get throws {
            var output = Data()
            try write(to: &output, depth: 0)
            return output
        }
    }

    private func write(to output: inout Data, depth: Int) throws {
        switch self {
        case .null:
            output.append(contentsOf: "null".utf8)
        case .bool(let value):
            output.append(contentsOf: (value ? "true" : "false").utf8)
        case .int(let value):
            output.append(contentsOf: String(value).utf8)
        case .double(let value):
            guard value.isFinite else {
                throw Client.Error(
                    .invalidRequest, message: "JSON cannot represent the number \(value).")
            }
            output.append(contentsOf: Self.text(of: value).utf8)
        case .string(let value):
            Self.write(value, to: &output)
        case .data(let mimeType, let value):
            Self.write(value.dataURLEncoded(mimeType: mimeType), to: &output)
        case .array where depth >= Self.maximumDepth, .object where depth >= Self.maximumDepth:
            throw Client.Error(
                .invalidRequest, message: "The request has too many levels of objects and arrays.")
        case .array(let elements):
            output.append(UInt8(ascii: "["))
            for (index, element) in elements.enumerated() {
                if index > 0 { output.append(UInt8(ascii: ",")) }
                try element.write(to: &output, depth: depth + 1)
            }
            output.append(UInt8(ascii: "]"))
        case .object(let object):
            output.append(UInt8(ascii: "{"))
            for (index, element) in object.enumerated() {
                if index > 0 { output.append(UInt8(ascii: ",")) }
                Self.write(element.key, to: &output)
                output.append(UInt8(ascii: ":"))
                try element.value.write(to: &output, depth: depth + 1)
            }
            output.append(UInt8(ascii: "}"))
        }
    }

    /// The text of a number in the form that Go writes.
    ///
    /// Go writes `8`, and not `8.0`, which the server does not accept for keywords
    /// such as `maxLength` in a JSON Schema.
    /// It writes an exponent only for very small and very large numbers.
    private static func text(of value: Double) -> String {
        let description = value.description
        if description.hasSuffix(".0") {
            return String(description.dropLast(2))
        }
        guard let index = description.firstIndex(of: "e"),
            let exponent = Int(description[description.index(after: index)...])
        else { return description }

        guard (1e-6..<1e21).contains(value.magnitude) else {
            return description.replacing("e-0", with: "e-")
        }
        let sign = value < 0 ? "-" : ""
        // The description has one digit before the point.
        let digits = description[..<index].filter(\.isNumber)
        if exponent < 0 {
            return "\(sign)0.\(String(repeating: "0", count: -exponent - 1))\(digits)"
        }
        return sign + digits + String(repeating: "0", count: max(0, exponent + 1 - digits.count))
    }

    /// Writes a string with the escape sequences that RFC 8259 requires.
    private static func write(_ string: String, to output: inout Data) {
        output.append(UInt8(ascii: "\""))
        for byte in string.utf8 {
            switch byte {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"):
                output.append(UInt8(ascii: "\\"))
                output.append(byte)
            case 0x00..<0x20:
                let digits = String(byte, radix: 16)
                output.append(contentsOf: (digits.count == 1 ? "\\u000" : "\\u00").utf8)
                output.append(contentsOf: digits.utf8)
            default:
                output.append(byte)
            }
        }
        output.append(UInt8(ascii: "\""))
    }
}
