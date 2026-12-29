import struct Foundation.Date
import class Foundation.ISO8601DateFormatter

/// Namespace for model-related types and functionality.
public enum Model {
    /// An identifier in the form of "[[host/]namespace/]model[:tag]".
    /// This structure is used to uniquely identify models in the Ollama ecosystem.
    ///
    /// ```swift
    /// let id: Model.ID = "hf.co/bartowski/Llama-3.2-1B-Instruct-GGUF:Q4_K_M"
    /// id.host  // "hf.co"
    /// id.namespace  // "bartowski"
    /// id.model  // "Llama-3.2-1B-Instruct-GGUF"
    /// id.tag  // "Q4_K_M"
    /// ```
    ///
    /// A string literal or interpolation that is not a valid identifier stops the program.
    /// Use ``init(rawValue:)`` for text that comes from a user.
    public struct ID: Hashable, Equatable, Comparable, RawRepresentable, CustomStringConvertible,
        ExpressibleByStringLiteral, ExpressibleByStringInterpolation, Codable, Sendable
    {
        /// The optional host of the registry that has the model, such as `hf.co`.
        ///
        /// The host can include a scheme and a port.
        public let host: String?

        /// The optional namespace of the model.
        /// Namespaces are used to organize models, often representing the creator or organization.
        public let namespace: String?

        /// The name of the model.
        /// This is the primary identifier for the model.
        public let model: String

        /// The optional tag (version) of the model.
        /// Tags are used to specify different versions or variations of the same model.
        public let tag: String?

        /// The raw string representation of the model identifier.
        public typealias RawValue = String

        // MARK: Hashable, Equatable & Comparable

        /// Hashes the identifier using the same case-insensitive semantics as equality.
        public func hash(into hasher: inout Hasher) {
            hasher.combine(rawValue.folding(options: .caseInsensitive, locale: nil))
        }

        /// Compares two `Model.ID` instances for equality.
        /// The comparison is case-insensitive.
        public static func == (lhs: Model.ID, rhs: Model.ID) -> Bool {
            return lhs.rawValue.caseInsensitiveCompare(rhs.rawValue) == .orderedSame
        }

        /// Compares two `Model.ID` instances for ordering.
        /// The comparison is case-insensitive.
        public static func < (lhs: Model.ID, rhs: Model.ID) -> Bool {
            return lhs.rawValue.caseInsensitiveCompare(rhs.rawValue) == .orderedAscending
        }

        // MARK: RawRepresentable

        /// Initializes a `Model.ID` from a raw string value.
        /// The raw value should be in the format `"[[host/]namespace/]model[:tag]"`.
        /// If the tag is empty, as in `"llama3.2:"`, the identifier has no tag.
        ///
        /// - Returns: `nil` if a different part of the identifier is empty, as in `"namespace/"`.
        public init?(rawValue: RawValue) {
            // A host can also contain slashes and colons, so start from the end.
            var components = rawValue.split(separator: "/", omittingEmptySubsequences: false)
            let modelAndTag = components.removeLast()
                .split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let namespace = components.popLast()
            let host = components.isEmpty ? nil : components.joined(separator: "/")

            guard let model = modelAndTag.first, !model.isEmpty, namespace != "", host != "" else {
                return nil
            }
            self.host = host
            self.namespace = namespace.map(String.init)
            self.model = String(model)
            self.tag = modelAndTag.dropFirst().first.flatMap { $0.isEmpty ? nil : String($0) }
        }

        /// Returns the raw string representation of the `Model.ID`.
        public var rawValue: String {
            let hostString = host.map { "\($0)/" } ?? ""
            let namespaceString = namespace.map { "\($0)/" } ?? ""
            let tagString = tag.map { ":\($0)" } ?? ""
            return "\(hostString)\(namespaceString)\(model)\(tagString)"
        }

        // MARK: CustomStringConvertible

        /// A textual representation of the `Model.ID`.
        public var description: String {
            return rawValue
        }

        // MARK: ExpressibleByStringLiteral

        /// Initializes a `Model.ID` from a string literal.
        public init(stringLiteral value: StringLiteralType) {
            self.init(rawValue: value)!
        }

        // MARK: ExpressibleByStringInterpolation

        /// Initializes a `Model.ID` from a string interpolation.
        public init(stringInterpolation: DefaultStringInterpolation) {
            self.init(rawValue: stringInterpolation.description)!
        }

        // MARK: Codable

        /// Decodes a `Model.ID` from a single string value.
        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let rawValue = try container.decode(String.self)
            guard let identifier = Model.ID(rawValue: rawValue) else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "Invalid Identifier string: \(rawValue)")
            }
            self = identifier
        }

        /// Encodes the `Model.ID` as a single string value.
        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }

        // MARK: Pattern Matching

        /// Defines the pattern matching operator for `Model.ID`.
        /// This allows for partial matching based on host, namespace, model name, and tag.
        /// The comparison is case-insensitive.
        public static func ~= (pattern: Model.ID, value: Model.ID) -> Bool {
            func matches(_ pattern: String?, _ value: String?) -> Bool {
                guard let pattern else { return true }
                return value?.caseInsensitiveCompare(pattern) == .orderedSame
            }

            return matches(pattern.host, value.host)
                && matches(pattern.namespace, value.namespace)
                && matches(pattern.model, value.model)
                && matches(pattern.tag, value.tag)
        }
    }

    // MARK: -

    /// Represents additional information about a model.
    public struct Details: Hashable, Codable, Sendable {
        /// The format of the model file (e.g., "gguf").
        public var format: String

        /// The primary family or architecture of the model (e.g., "llama").
        public var family: String

        /// Additional families or architectures the model belongs to, if any.
        public var families: [String]?

        /// The parameter size of the model (e.g., "7B", "13B").
        public var parameterSize: String

        /// The quantization level of the model (e.g., "Q4_0").
        public var quantizationLevel: String

        /// The parent model, if this model is derived from another.
        public var parentModel: String?

        /// The maximum context length of the model, if reported by the server.
        ///
        /// A list of models has this value. The response of `showModel` has it in ``Client/ShowModelResponse/info``.
        public var contextLength: Int?

        /// The length of the embedding vectors of the model, if reported by the server.
        ///
        /// A list of models has this value. The response of `showModel` has it in ``Client/ShowModelResponse/info``.
        public var embeddingLength: Int?

        /// Coding keys for mapping JSON keys to struct properties.
        private enum CodingKeys: String, CodingKey {
            case format, family, families
            case parameterSize = "parameter_size"
            case quantizationLevel = "quantization_level"
            case parentModel = "parent_model"
            case contextLength = "context_length"
            case embeddingLength = "embedding_length"
        }

        /// Creates a model details object.
        ///
        /// Set the other properties after you create the object.
        ///
        /// - Parameters:
        ///   - format: The format of the model file (e.g., "gguf").
        ///   - family: The primary family or architecture of the model (e.g., "llama").
        ///   - families: Additional families or architectures the model belongs to, if any.
        ///   - parameterSize: The parameter size of the model (e.g., "7B", "13B").
        ///   - quantizationLevel: The quantization level of the model (e.g., "Q4_0").
        ///   - parentModel: The parent model, if this model is derived from another.
        public init(
            format: String,
            family: String,
            families: [String]? = nil,
            parameterSize: String,
            quantizationLevel: String,
            parentModel: String? = nil
        ) {
            self.format = format
            self.family = family
            self.families = families
            self.parameterSize = parameterSize
            self.quantizationLevel = quantizationLevel
            self.parentModel = parentModel
        }
    }

    /// The values that a model accepts for `think`.
    public struct Thinking: Hashable, Codable, Sendable {
        /// The values that the model accepts, such as `true`, `false`, or `"high"`.
        ///
        /// A model that cannot think has only the value `false`.
        public var values: [Think]

        /// The value that the server uses if a request has none.
        public var `default`: Think

        /// Creates a thinking object.
        ///
        /// - Parameters:
        ///   - values: The values that the model accepts.
        ///   - default: The value that the server uses if a request has none.
        public init(values: [Think], default: Think) {
            self.values = values
            self.default = `default`
        }
    }

    /// Represents a capability that a model may support.
    public struct Capability: Hashable, Comparable, RawRepresentable, Sendable, Codable,
        ExpressibleByStringLiteral, CustomStringConvertible
    {
        public typealias RawValue = String

        public let rawValue: String

        public init(rawValue: String) {
            self.rawValue = rawValue
        }

        public var description: String { rawValue }

        public init(stringLiteral value: StringLiteralType) {
            self.init(rawValue: value)
        }

        public static func < (lhs: Capability, rhs: Capability) -> Bool {
            return lhs.rawValue < rhs.rawValue
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let rawValue = try container.decode(String.self)
            self.init(rawValue: rawValue)
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }

        /// The ability to generate text completions based on a prompt.
        public static let completion: Capability = "completion"

        /// The ability to use tools and function calling capabilities.
        public static let tools: Capability = "tools"

        /// The ability to insert text at a specific position in the context.
        public static let insert: Capability = "insert"

        /// The ability to process and understand visual inputs.
        public static let vision: Capability = "vision"

        /// The ability to generate embeddings for text inputs.
        public static let embedding: Capability = "embedding"

        /// The ability to provide thinking/reasoning steps in the output.
        public static let thinking: Capability = "thinking"

        /// The ability to generate images.
        public static let image: Capability = "image"

        /// The ability to process and understand audio inputs.
        public static let audio: Capability = "audio"

        /// The ability to answer System One questions.
        public static let decision: Capability = "decision"

        /// The ability to generate speech.
        public static let speech: Capability = "speech"
    }
}
