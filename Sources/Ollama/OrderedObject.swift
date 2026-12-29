/// A JSON object that keeps the order of its keys.
///
/// Many models read the parameters of a tool, the options of a question,
/// and similar objects in the order of the request,
/// so a different order can cause a different response.
/// A Swift `Dictionary` has no order, and its order changes each time that a program runs.
///
/// You can create an ordered object with a dictionary literal:
///
/// ```swift
/// let criteria: OrderedObject<String> = [
///     "billing": "Payment, refund, or invoice request",
///     "bug": "The product does not work as expected",
/// ]
/// ```
///
/// Two ordered objects are equal if they have the same keys and values in the same order.
/// To compare them without the order of their keys, compare each ``dictionary``.
///
/// - Note: An object from a ``Client`` has its keys in the order of the server's response.
///   `JSONEncoder` and `JSONDecoder` do not keep the order of the keys,
///   so an object that you decode has its keys in alphabetical order,
///   and it can be different from the object that you encoded.
public struct OrderedObject<Value> {
    /// The keys, in order.
    public private(set) var keys: [String]

    private var storage: [String: Value]

    /// Creates an empty object.
    public init() {
        self.keys = []
        self.storage = [:]
    }

    /// Creates an object from a dictionary literal, in the order of the literal.
    ///
    /// If the literal contains a key more than once, the object has the last value for the key.
    ///
    /// - Parameter keysAndValues: The keys and values of the object.
    public init(_ keysAndValues: KeyValuePairs<String, Value>) {
        self.init(keysAndValues.map { ($0.key, $0.value) })
    }

    // The compiler prefers `Dictionary` for the type of a dictionary literal,
    // and a dictionary does not keep the order of the literal.
    // The attribute makes the compiler use `KeyValuePairs`.

    /// Creates an object from a dictionary, with its keys in alphabetical order.
    ///
    /// - Parameter dictionary: The keys and values of the object.
    @_disfavoredOverload
    public init(_ dictionary: [String: Value]) {
        self.keys = dictionary.keys.sorted()
        self.storage = dictionary
    }

    /// Creates an object from a sequence of keys and values, in the order of the sequence.
    ///
    /// If the sequence contains a key more than once, the object has the last value for the key.
    ///
    /// - Parameter keysAndValues: The keys and values of the object.
    @_disfavoredOverload
    public init(_ keysAndValues: some Sequence<(String, Value)>) {
        self.init()
        for (key, value) in keysAndValues {
            updateValue(value, forKey: key)
        }
    }

    /// The values, in the order of their keys.
    public var values: [Value] {
        map(\.value)
    }

    /// The keys and values, without the order of the keys.
    public var dictionary: [String: Value] {
        storage
    }

    /// The value for a key, or `nil` if the object does not contain the key.
    ///
    /// A new key goes after the other keys.
    /// An existing key keeps its position.
    /// To remove a key, set its value to `nil`.
    public subscript(key: String) -> Value? {
        get { storage[key] }
        set {
            if let newValue {
                updateValue(newValue, forKey: key)
            } else {
                removeValue(forKey: key)
            }
        }
    }

    /// Sets the value for a key.
    ///
    /// Use this function when the values are optional, to set the value of a key to `nil`.
    ///
    /// - Parameters:
    ///   - value: The new value.
    ///   - key: The key. A new key goes after the other keys. An existing key keeps its position.
    public mutating func updateValue(_ value: Value, forKey key: String) {
        if storage.updateValue(value, forKey: key) == nil {
            keys.append(key)
        }
    }

    /// Removes a key and its value.
    ///
    /// - Parameter key: The key to remove.
    /// - Returns: The value of the key, or `nil` if the object does not contain the key.
    @discardableResult
    public mutating func removeValue(forKey key: String) -> Value? {
        guard let value = storage.removeValue(forKey: key) else { return nil }
        keys.removeAll { $0 == key }
        return value
    }

    /// Returns an object with the keys and values that satisfy a condition, in the same order.
    ///
    /// - Parameter isIncluded: Whether the result contains a key and its value.
    public func filter(
        _ isIncluded: (_ element: (key: String, value: Value)) throws -> Bool
    ) rethrows -> OrderedObject {
        var object = OrderedObject()
        for element in self where try isIncluded(element) {
            object.updateValue(element.value, forKey: element.key)
        }
        return object
    }

    /// Returns an object with the same keys, in the same order, and different values.
    ///
    /// - Parameter transform: A function that returns the new value for a value.
    public func mapValues<T>(_ transform: (Value) throws -> T) rethrows -> OrderedObject<T> {
        var object = OrderedObject<T>()
        for (key, value) in self {
            object.updateValue(try transform(value), forKey: key)
        }
        return object
    }

    /// Returns an object that also contains the keys and values of another object.
    ///
    /// The new keys go after the keys of this object.
    ///
    /// - Parameters:
    ///   - other: The object to add.
    ///   - combine: A function that returns the value for a key that is in both objects.
    ///     Its parameters are the value in this object and the value in the other object.
    public func merging(
        _ other: OrderedObject, uniquingKeysWith combine: (Value, Value) throws -> Value
    ) rethrows -> OrderedObject {
        var object = self
        for (key, value) in other {
            object.updateValue(try storage[key].map { try combine($0, value) } ?? value, forKey: key)
        }
        return object
    }
}

extension OrderedObject: Sendable where Value: Sendable {}

// MARK: - Equatable & Hashable

extension OrderedObject: Equatable where Value: Equatable {
    public static func == (lhs: OrderedObject, rhs: OrderedObject) -> Bool {
        lhs.keys == rhs.keys && lhs.storage == rhs.storage
    }
}

extension OrderedObject: Hashable where Value: Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(keys)
        hasher.combine(storage)
    }
}

// MARK: - RandomAccessCollection

extension OrderedObject: RandomAccessCollection {
    public var startIndex: Int { keys.startIndex }
    public var endIndex: Int { keys.endIndex }

    public subscript(position: Int) -> (key: String, value: Value) {
        let key = keys[position]
        return (key: key, value: storage[key]!)
    }
}

// MARK: - ExpressibleByDictionaryLiteral

extension OrderedObject: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, Value)...) {
        self.init(elements)
    }
}

// MARK: - Codable

extension OrderedObject: Decodable where Value: Decodable {
    public init(from decoder: Decoder) throws {
        // Read the order before the values, because each level of a value uses the stack.
        let order = decoder.userInfo[JSONKeyOrder.userInfoKey] as? JSONKeyOrder
        let keys = order?.keys(at: decoder.codingPath)

        let container = try decoder.singleValueContainer()
        self.init(try container.decode([String: Value].self))

        if let keys {
            var known = Set<String>()
            let keys = keys.filter { storage.keys.contains($0) && known.insert($0).inserted }
            if keys.count == storage.count {
                self.keys = keys
            }
        }
    }
}

extension OrderedObject: Encodable where Value: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(storage)
    }
}

// MARK: - CustomStringConvertible

extension OrderedObject: CustomStringConvertible {
    public var description: String {
        guard !isEmpty else { return "[:]" }
        let elements = map { "\(String(reflecting: $0.key)): \(String(reflecting: $0.value))" }
        return "[\(elements.joined(separator: ", "))]"
    }
}
