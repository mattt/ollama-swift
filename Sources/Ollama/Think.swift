/// How a model thinks before it responds.
///
/// Use a Boolean to turn thinking on or off,
/// or a string for a level that the model defines:
///
/// ```swift
/// try await client.chat(model: "deepseek-r1", messages: messages, think: true)
/// try await client.chat(model: "gpt-oss", messages: messages, think: .high)
/// try await client.chat(model: "qwen4", messages: messages, think: "xhigh")
/// ```
///
/// If the model does not have the level, the server uses the default of the model
/// or gives an error.
/// Without a value, the server uses the default of the model, which can be to think.
/// In Swift, `think: .none` means no value. To send the level `none`, write `think: "none"`.
/// To learn the values that a model accepts,
/// see ``Client/ShowModelResponse/thinking``.
public struct Think: Hashable, Sendable {
    private enum Value: Hashable {
        case enabled(Bool)
        case level(String)
    }

    private let value: Value

    /// Turns thinking on or off.
    ///
    /// - Parameter isEnabled: Whether the model thinks.
    public init(_ isEnabled: Bool) {
        self.value = .enabled(isEnabled)
    }

    /// Turns thinking on with a level that the model defines.
    ///
    /// - Parameter level: The name of the level.
    public init(level: String) {
        self.value = .level(level)
    }

    /// The least thinking of the common levels.
    public static let low = Think(level: "low")

    /// The middle of the common levels.
    public static let medium = Think(level: "medium")

    /// A high level of thinking.
    public static let high = Think(level: "high")

    /// The most thinking of the common levels.
    public static let max = Think(level: "max")

    /// The name of the level, or `nil` if the value is a Boolean.
    public var level: String? {
        guard case .level(let level) = value else { return nil }
        return level
    }

    /// Whether the model thinks, or `nil` if the value is a level.
    ///
    /// Some models have a level that turns thinking off, such as `none`.
    public var isEnabled: Bool? {
        guard case .enabled(let isEnabled) = value else { return nil }
        return isEnabled
    }

    /// The value as part of a request.
    var requestValue: Ollama.Value {
        switch value {
        case .enabled(let isEnabled):
            return .bool(isEnabled)
        case .level(let level):
            return .string(level)
        }
    }
}

// MARK: - ExpressibleByBooleanLiteral

extension Think: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) {
        self.init(value)
    }
}

// MARK: - ExpressibleByStringLiteral

extension Think: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        self.init(level: value)
    }
}

// MARK: - CustomStringConvertible

extension Think: CustomStringConvertible {
    public var description: String {
        switch value {
        case .enabled(let isEnabled):
            return isEnabled.description
        case .level(let level):
            return level
        }
    }
}

// MARK: - Codable

extension Think: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let isEnabled = try? container.decode(Bool.self) {
            self.init(isEnabled)
        } else {
            self.init(level: try container.decode(String.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case .enabled(let isEnabled):
            try container.encode(isEnabled)
        case .level(let level):
            try container.encode(level)
        }
    }
}
