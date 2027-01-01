import Foundation

/// Namespace for System One types and functionality.
///
/// System One answers choice, yes/no, and scoring questions about a shared state
/// with a model trained for decisions, such as Nimble.
/// It requires Ollama v0.35.0 or later,
/// or v0.40.5 or later for cloud models.
/// For the current `nimble` model, use v0.40.4 or later.
///
/// - SeeAlso: [System One API Documentation](https://docs.ollama.com/api/systemone)
public enum SystemOne {
    /// The content of a request's state or a question's instructions.
    ///
    /// A nonempty string,
    /// or an object or array serialized as JSON text.
    /// The content is not interpreted as chat messages or multimodal input.
    public enum Content: Hashable, Sendable {
        /// A string value.
        case string(String)

        /// An object value, keyed by string.
        case object(Value.Object)

        /// An array value.
        case array([Value])
    }

    /// A question about the shared state.
    ///
    /// Create a question with ``choice(instructions:criteria:)``,
    /// ``noul(instructions:criteria:)``, or ``score(instructions:criteria:)``.
    ///
    /// Answers are not passed to later questions,
    /// but some models read all questions together.
    public struct Question: Hashable, Sendable {
        /// Descriptions for the two outcomes of a yes/no question.
        ///
        /// An omitted description uses a model-specific default.
        public struct NoulCriteria: Hashable, Codable, Sendable {
            /// The description of the `true` outcome, if any.
            public var whenTrue: String?

            /// The description of the `false` outcome, if any.
            public var whenFalse: String?

            private enum CodingKeys: String, CodingKey {
                case whenTrue = "true"
                case whenFalse = "false"
            }

            /// Creates criteria for a yes/no question.
            ///
            /// - Parameters:
            ///   - whenTrue: The description of the `true` outcome, if any.
            ///   - whenFalse: The description of the `false` outcome, if any.
            public init(whenTrue: String? = nil, whenFalse: String? = nil) {
                self.whenTrue = whenTrue
                self.whenFalse = whenFalse
            }
        }

        fileprivate enum Criteria: Hashable {
            case choice(OrderedObject<String?>)
            case noul(NoulCriteria?)
            case score([String])
        }

        /// The instructions for the question.
        public var instructions: Content

        fileprivate var criteria: Criteria

        /// The type of the question: `choice`, `noul`, or `score`.
        public var type: String {
            switch criteria {
            case .choice: return "choice"
            case .noul: return "noul"
            case .score: return "score"
            }
        }

        /// The description of each option of a choice question, by its key,
        /// or `nil` if the question has a different type.
        public var choiceCriteria: OrderedObject<String?>? {
            guard case .choice(let criteria) = criteria else { return nil }
            return criteria
        }

        /// The descriptions of the outcomes of a yes/no question,
        /// or `nil` if the question has no descriptions or a different type.
        public var noulCriteria: NoulCriteria? {
            guard case .noul(let criteria) = criteria else { return nil }
            return criteria
        }

        /// The description of each level of a scoring question, from the lowest to the highest,
        /// or `nil` if the question has a different type.
        public var scoreCriteria: [String]? {
            guard case .score(let criteria) = criteria else { return nil }
            return criteria
        }

        /// Creates a question that chooses one option from the criteria.
        ///
        /// Most models read the options in the order of the criteria,
        /// so a different order can cause a different answer.
        ///
        /// - Parameters:
        ///   - instructions: The instructions for the question.
        ///   - criteria: The description of each option by its key,
        ///     or `nil` for an option without a description.
        /// - Returns: A choice question.
        public static func choice(
            instructions: Content, criteria: OrderedObject<String?>
        ) -> Question {
            Question(instructions: instructions, criteria: .choice(criteria))
        }

        /// Creates a yes/no question.
        ///
        /// - Parameters:
        ///   - instructions: The instructions for the question.
        ///   - criteria: The descriptions of the `true` and `false` outcomes, if any.
        /// - Returns: A yes/no question.
        public static func noul(
            instructions: Content, criteria: NoulCriteria? = nil
        ) -> Question {
            Question(instructions: instructions, criteria: .noul(criteria))
        }

        /// Creates a question that scores the state against ordered criteria.
        ///
        /// - Parameters:
        ///   - instructions: The instructions for the question.
        ///   - criteria: The description of each level, from the lowest score (index 0) to the highest.
        ///     The criteria define a scale from 0 to the number of criteria minus 1.
        /// - Returns: A scoring question.
        public static func score(instructions: Content, criteria: [String]) -> Question {
            Question(instructions: instructions, criteria: .score(criteria))
        }
    }

    /// The answer to a question.
    ///
    /// Use the property for the type of the question:
    ///
    /// ```swift
    /// if let label = response.answers["label"]?.choice {
    ///     print("Label: \(label.option) (confidence: \(label.confidence))")
    /// }
    /// ```
    public struct Answer: Hashable, Sendable {
        /// The answer to a choice question.
        public struct Choice: Hashable, Sendable {
            /// The key of the option with the highest probability.
            ///
            /// If options have the same probability, this is the first of them in the request.
            public var option: String

            /// The probability of each option, by its key, in the order of the request.
            public var probabilities: OrderedObject<Double>

            /// How strongly the model favors one answer over the others, from 0 to 1.
            ///
            /// This is not the probability that the answer is correct.
            public var confidence: Double
        }

        /// The answer to a yes/no question.
        public struct Noul: Hashable, Sendable {
            /// The probability of `true` among the `false` and `true` candidates, from 0 to 1.
            public var probability: Double
        }

        /// The answer to a scoring question.
        public struct Score: Hashable, Sendable {
            /// The average of the indices of the criteria, weighted by their probability.
            ///
            /// The value is not rounded to a level or normalized to 0–1.
            public var value: Double

            /// The description of each criterion, by its zero-based index as a string.
            public var legend: OrderedObject<String>

            /// The probability of each criterion, by its zero-based index as a string.
            public var probabilities: OrderedObject<Double>

            /// How strongly the model favors one answer over the others, from 0 to 1.
            ///
            /// This is not the probability that the answer is correct.
            public var confidence: Double
        }

        fileprivate enum Content: Hashable {
            case choice(Choice)
            case noul(Noul)
            case score(Score)
            case other(Value.Object)
        }

        /// The type of the answer: `choice`, `noul`, `score`,
        /// or a type that this version of the package does not know.
        public let type: String

        fileprivate let content: Content

        /// The answer to a choice question, or `nil` if the answer has a different type.
        public var choice: Choice? {
            guard case .choice(let answer) = content else { return nil }
            return answer
        }

        /// The answer to a yes/no question, or `nil` if the answer has a different type.
        public var noul: Noul? {
            guard case .noul(let answer) = content else { return nil }
            return answer
        }

        /// The answer to a scoring question, or `nil` if the answer has a different type.
        public var score: Score? {
            guard case .score(let answer) = content else { return nil }
            return answer
        }

        /// Creates an answer to a choice question.
        ///
        /// - Parameters:
        ///   - choice: The key of the option with the highest probability.
        ///   - probabilities: The probability of each option, by its key.
        ///   - confidence: How strongly the model favors one answer over the others.
        /// - Returns: An answer of the type `choice`.
        public static func choice(
            choice: String, probabilities: OrderedObject<Double>, confidence: Double
        ) -> Answer {
            let answer = Choice(
                option: choice, probabilities: probabilities, confidence: confidence)
            return Answer(type: "choice", content: .choice(answer))
        }

        /// Creates an answer to a yes/no question.
        ///
        /// - Parameter probability: The probability of `true`.
        /// - Returns: An answer of the type `noul`.
        public static func noul(probability: Double) -> Answer {
            Answer(type: "noul", content: .noul(Noul(probability: probability)))
        }

        /// Creates an answer to a scoring question.
        ///
        /// - Parameters:
        ///   - score: The average of the indices of the criteria, weighted by their probability.
        ///   - legend: The description of each criterion, by its zero-based index as a string.
        ///   - probabilities: The probability of each criterion, by its zero-based index as a string.
        ///   - confidence: How strongly the model favors one answer over the others.
        /// - Returns: An answer of the type `score`.
        public static func score(
            score: Double, legend: OrderedObject<String>, probabilities: OrderedObject<Double>,
            confidence: Double
        ) -> Answer {
            let answer = Score(
                value: score, legend: legend, probabilities: probabilities, confidence: confidence)
            return Answer(type: "score", content: .score(answer))
        }
    }
}

// MARK: - Request Values

extension SystemOne.Content {
    /// The content as part of a request.
    var value: Value {
        switch self {
        case .string(let value):
            return .string(value)
        case .object(let value):
            return .object(value)
        case .array(let value):
            return .array(value)
        }
    }
}

extension SystemOne.Question {
    /// The question as part of a request.
    var value: Value {
        var object: Value.Object = ["type": .string(type), "instructions": instructions.value]
        switch criteria {
        case .choice(let options):
            var criteria: Value.Object = [:]
            for (key, description) in options {
                criteria[key] = description.map { .string($0) } ?? .null
            }
            object["criteria"] = .object(criteria)
        case .noul(let outcomes?):
            var criteria: Value.Object = [:]
            criteria["true"] = outcomes.whenTrue.map { .string($0) }
            criteria["false"] = outcomes.whenFalse.map { .string($0) }
            object["criteria"] = .object(criteria)
        case .noul(nil):
            break
        case .score(let levels):
            object["criteria"] = .array(levels.map { .string($0) })
        }
        return .object(object)
    }
}

// MARK: - Codable

extension SystemOne.Content: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()

        switch try container.decode(Value.self) {
        case .string(let value):
            self = .string(value)
        case .object(let value):
            self = .object(value)
        case .array(let value):
            self = .array(value)
        default:
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Content must be a string, object, or array")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()

        switch self {
        case .string(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        }
    }
}

extension SystemOne.Question: Codable {
    private enum CodingKeys: String, CodingKey {
        case type
        case instructions
        case criteria
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let instructions = try container.decode(SystemOne.Content.self, forKey: .instructions)

        switch try container.decode(String.self, forKey: .type) {
        case "choice":
            self = .choice(
                instructions: instructions,
                criteria: try container.decode(OrderedObject<String?>.self, forKey: .criteria))
        case "noul":
            self = .noul(
                instructions: instructions,
                criteria: try container.decodeIfPresent(NoulCriteria.self, forKey: .criteria))
        case "score":
            self = .score(
                instructions: instructions,
                criteria: try container.decode([String].self, forKey: .criteria))
        case let type:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: container, debugDescription: "Unknown question type: \(type)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        try value.encode(to: encoder)
    }
}

extension SystemOne.Answer: Codable {
    private enum CodingKeys: String, CodingKey {
        case type
        case choice
        case noul
        case score
        case legend
        case probabilities
        case confidence
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        switch try container.decode(String.self, forKey: .type) {
        case "choice":
            self = .choice(
                choice: try container.decode(String.self, forKey: .choice),
                probabilities: try container.decode(OrderedObject<Double>.self, forKey: .probabilities),
                confidence: try container.decode(Double.self, forKey: .confidence)
            )
        case "noul":
            self = .noul(probability: try container.decode(Double.self, forKey: .noul))
        case "score":
            self = .score(
                score: try container.decode(Double.self, forKey: .score),
                legend: try container.decode(OrderedObject<String>.self, forKey: .legend),
                probabilities: try container.decode(OrderedObject<Double>.self, forKey: .probabilities),
                confidence: try container.decode(Double.self, forKey: .confidence)
            )
        case let type:
            self.init(type: type, content: .other(try Value.Object(from: decoder)))
        }
    }

    public func encode(to encoder: Encoder) throws {
        if case .other(let object) = content {
            return try object.encode(to: encoder)
        }

        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        switch content {
        case .choice(let answer):
            try container.encode(answer.option, forKey: .choice)
            try container.encode(answer.probabilities, forKey: .probabilities)
            try container.encode(answer.confidence, forKey: .confidence)
        case .noul(let answer):
            try container.encode(answer.probability, forKey: .noul)
        case .score(let answer):
            try container.encode(answer.value, forKey: .score)
            try container.encode(answer.legend, forKey: .legend)
            try container.encode(answer.probabilities, forKey: .probabilities)
            try container.encode(answer.confidence, forKey: .confidence)
        case .other:
            break
        }
    }
}

// MARK: - ExpressibleByStringLiteral

extension SystemOne.Content: ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
    public init(stringLiteral value: StringLiteralType) {
        self = .string(value)
    }

    public init(stringInterpolation: DefaultStringInterpolation) {
        self = .string(stringInterpolation.description)
    }
}

// MARK: - ExpressibleByArrayLiteral

extension SystemOne.Content: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: Value...) {
        self = .array(elements)
    }
}

// MARK: - ExpressibleByDictionaryLiteral

extension SystemOne.Content: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, Value)...) {
        self = .object(Value.Object(elements))
    }
}
