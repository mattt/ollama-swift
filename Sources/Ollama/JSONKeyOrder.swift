import Foundation

/// The order of the keys of each object in a JSON text.
///
/// `JSONDecoder` does not give this order to the types that it decodes.
/// The client puts the order in the `userInfo` of its decoder,
/// and an ``OrderedObject`` finds its keys there with its coding path.
///
/// Many responses contain no ordered object, and some of them are large,
/// so this type reads the text when an object asks for its keys for the first time.
final class JSONKeyOrder: @unchecked Sendable {
    /// The key for this type in the `userInfo` of a decoder.
    static let userInfoKey = CodingUserInfoKey(rawValue: "Ollama.JSONKeyOrder")!

    private enum State {
        case text(Data)
        case parsed(Node?)
    }

    private let lock = NSLock()
    // The lock protects this property.
    private var state: State

    /// - Parameter data: A JSON text in UTF-8.
    init(_ data: Data) {
        self.state = .text(data)
    }

    /// Returns the keys of the object at a coding path, in the order of the text,
    /// or `nil` if the text has no object there.
    ///
    /// If an object contains a key more than once, the result does also.
    func keys(at path: [any CodingKey]) -> [String]? {
        var node = root
        for key in path {
            if let members = node?.members {
                node = members[key.stringValue]
            } else {
                node = key.intValue.flatMap { node?.elements[$0] }
            }
        }
        return node?.keys
    }

    /// The number of objects and arrays that a response can contain one inside another.
    ///
    /// The limit is less than ``Value/maximumDepth``,
    /// so an app can put each part of a response into a request or into its own objects.
    static let maximumDepth = 64

    /// Whether a decoder uses the first value if an object contains a key more than once.
    ///
    /// The documentation of `JSONDecoder` does not specify the value, so this property finds it.
    private static let usesFirstValue: Bool = {
        let object = try? JSONDecoder().decode([String: Int].self, from: Data(#"{"a":1,"a":2}"#.utf8))
        return object?["a"] == 1
    }()

    private var root: Node? {
        lock.withLock {
            switch state {
            case .parsed(let root):
                return root
            case .text(let data):
                let root = data.withUnsafeBytes { buffer -> Node? in
                    var scanner = Scanner(bytes: buffer.bindMemory(to: UInt8.self))
                    return try? scanner.value()
                }
                state = .parsed(root)
                return root
            }
        }
    }
}

// MARK: -

extension JSONKeyOrder {
    /// An object or an array in the text.
    private final class Node {
        /// The keys of an object, or `nil` for an array.
        var keys: [String]?
        /// The objects and arrays in an object, or `nil` for an array.
        var members: [String: Node]?
        /// The objects and arrays in an array, by index.
        var elements: [Int: Node] = [:]
    }

    /// Finds the objects and arrays in a JSON text.
    ///
    /// The decoder has already checked the text,
    /// so this type does not find each error in a text that is not valid.
    private struct Scanner {
        struct InvalidText: Swift.Error {}

        let bytes: UnsafeBufferPointer<UInt8>
        var position: Int
        private var depth = 0

        init(bytes: UnsafeBufferPointer<UInt8>) {
            self.bytes = bytes
            // The decoder accepts a byte order mark before the text.
            let mark: [UInt8] = [0xEF, 0xBB, 0xBF]
            self.position = bytes.starts(with: mark) ? mark.count : 0
        }

        /// Reads a value, and returns it if it is an object or an array.
        ///
        /// The decoder does not use the levels below ``JSONKeyOrder/maximumDepth``.
        mutating func value() throws -> Node? {
            switch try token() {
            case let bracket where bracket == UInt8(ascii: "{") || bracket == UInt8(ascii: "["):
                position += 1
                guard depth < JSONKeyOrder.maximumDepth else {
                    try skipToClosingBracket()
                    return nil
                }
                depth += 1
                defer { depth -= 1 }
                return bracket == UInt8(ascii: "{") ? try object() : try array()
            case UInt8(ascii: "\""):
                _ = try string()
            default:
                // A closing bracket in the wrong place is not a value.
                guard !Self.isSeparator(bytes[position]) else { throw InvalidText() }
                while position < bytes.count, !Self.isSeparator(bytes[position]) {
                    position += 1
                }
            }
            return nil
        }

        private mutating func object() throws -> Node {
            let node = Node()
            var keys: [String] = []
            var known = Set<String>()
            var members: [String: Node] = [:]
            while try token() != UInt8(ascii: "}") {
                let key = try Self.text(of: string())
                let member = try value()
                if !JSONKeyOrder.usesFirstValue || !known.contains(key) {
                    members[key] = member
                }
                keys.append(key)
                known.insert(key)
            }
            position += 1
            node.keys = keys
            node.members = members
            return node
        }

        private mutating func array() throws -> Node {
            let node = Node()
            var index = 0
            while try token() != UInt8(ascii: "]") {
                if let element = try value() {
                    node.elements[index] = element
                }
                index += 1
            }
            position += 1
            return node
        }

        /// Goes to the end of an object or an array.
        private mutating func skipToClosingBracket() throws {
            var open = 1
            while open > 0 {
                guard position < bytes.count else { throw InvalidText() }
                switch bytes[position] {
                case UInt8(ascii: "\""):
                    _ = try string()
                    continue
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    open += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    open -= 1
                default:
                    break
                }
                position += 1
            }
        }

        /// Goes to the start of the next key, value, or closing bracket.
        private mutating func token() throws -> UInt8 {
            while position < bytes.count {
                let byte = bytes[position]
                if byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") || !Self.isSeparator(byte) {
                    return byte
                }
                position += 1
            }
            throw InvalidText()
        }

        /// Reads a string, and returns its bytes with the quotation marks.
        private mutating func string() throws -> UnsafeBufferPointer<UInt8>.SubSequence {
            guard position < bytes.count, bytes[position] == UInt8(ascii: "\"") else {
                throw InvalidText()
            }
            let start = position
            position += 1
            while position < bytes.count {
                switch bytes[position] {
                case UInt8(ascii: "\\"):
                    position += 2
                case UInt8(ascii: "\""):
                    position += 1
                    return bytes[start..<position]
                default:
                    position += 1
                }
            }
            throw InvalidText()
        }

        private static func text(of string: UnsafeBufferPointer<UInt8>.SubSequence) throws -> String {
            if string.contains(UInt8(ascii: "\\")) {
                return try JSONDecoder().decode(String.self, from: Data(string))
            }
            return String(decoding: string.dropFirst().dropLast(), as: UTF8.self)
        }

        private static func isSeparator(_ byte: UInt8) -> Bool {
            switch byte {
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r"), UInt8(ascii: "\n"),
                UInt8(ascii: ","), UInt8(ascii: ":"), UInt8(ascii: "}"), UInt8(ascii: "]"):
                return true
            default:
                return false
            }
        }
    }
}
