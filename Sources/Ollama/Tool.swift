/// Protocol defining the requirements for a tool that can be used with Ollama
public protocol ToolProtocol: Sendable {
    /// The JSON Schema describing the tool's interface
    ///
    /// Many models read the parameters in the order of the schema.
    /// A ``Value`` or a ``Value/Object`` keeps the order of its keys.
    /// The client sends the keys of a schema of another type in alphabetical order.
    var schema: any (Codable & Sendable) { get }
}

/// A type representing a tool that can be used with Ollama.
///
/// Tools allow models to perform complex tasks
/// or interact with the outside world by calling functions, APIs,
/// or other services.
///
/// Tools can be provided to Ollama models that support tool calling
/// (like Llama 3.2, Qwen 3.5, etc.) to extend their capabilities.
public struct Tool<Input: Codable, Output: Codable>: ToolProtocol {
    /// A JSON Schema for the tool.
    ///
    /// Models use the schema to understand when and how to use the tool.
    /// The schema includes the tool's name, description, and parameter specifications.
    ///
    /// - Example:
    /// ```swift
    /// var schema: Value {
    ///     [
    ///         "type": "function",
    ///         "function": [
    ///             "name": "get_current_weather",
    ///             "description": "Get the current weather for a location",
    ///             "parameters": [
    ///                 "type": "object",
    ///                 "properties": [
    ///                     "location": [
    ///                         "type": "string",
    ///                         "description": "The location to get the weather for, e.g. San Francisco, CA"
    ///                     ],
    ///                     "format": [
    ///                         "type": "string",
    ///                         "description": "The format to return the weather in, e.g. 'celsius' or 'fahrenheit'",
    ///                         "enum": ["celsius", "fahrenheit"]
    ///                     ]
    ///                 ],
    ///                 "required": ["location", "format"]
    ///             ]
    ///         ]
    ///     ]
    /// }
    /// ```
    public var schema: any (Codable & Sendable) { schemaValue }
    private(set) var schemaValue: Value

    /// The tool's implementation.
    ///
    /// This is the function that will be called when the tool is called.
    ///
    /// - Parameter input: The input parameters for the tool
    /// - Returns: The output of the tool operation
    /// - Throws: Any errors that occur during tool execution
    /// - SeeAlso: `callAsFunction(_:)`
    private let implementation: @Sendable (Input) async throws -> Output

    /// Creates a new tool with the given schema and implementation.
    ///
    /// - Parameters:
    ///   - schema: The definition of the function: an object with the `name`, the `description`,
    ///     and the `parameters` as a complete JSON Schema.
    ///     The property ``schema`` puts this object in the property `function`.
    ///   - implementation: The function that implements the tool's behavior
    public init(
        schema: Value.Object,
        implementation: @Sendable @escaping (Input) async throws -> Output
    ) {
        self.schemaValue = Value.object([
            "type": .string("function"),
            "function": .object(schema),
        ])
        self.implementation = implementation
    }

    /// Creates a new tool with the given name, description, and implementation.
    ///
    /// ```swift
    /// let weatherTool = Tool(
    ///     name: "get_current_weather",
    ///     description: "Get the current weather for a location",
    ///     parameters: [
    ///         "location": [
    ///             "type": "string",
    ///             "description": "The location to get the weather for"
    ///         ]
    ///     ],
    ///     required: ["location"]
    /// ) { (input: WeatherInput) async throws -> WeatherOutput in
    ///     // Implementation here
    /// }
    /// ```
    ///
    /// Many models read the parameters in the order that you give them.
    ///
    /// - Parameters:
    ///   - name: The name of the tool
    ///   - description: A description of what the tool does
    ///   - parameters: The JSON Schema of each parameter, by the name of the parameter.
    ///     To use other keywords, such as `$defs`, pass a complete JSON Schema
    ///     that has the type `object` and `properties`.
    ///   - required: The required parameters of the tool.
    ///               If not provided, all parameters are optional,
    ///               unless `parameters` is a complete JSON Schema with a `required` list.
    ///   - implementation: The function that implements the tool's behavior
    /// - Returns: A new Tool instance
    public init(
        name: String,
        description: String,
        parameters: Value.Object,
        required: [String] = [],
        implementation: @Sendable @escaping (Input) async throws -> Output
    ) {
        var schema: Value.Object
        if parameters["type"] == "object", parameters["properties"]?.objectValue != nil {
            // The parameters are a complete JSON Schema.
            schema = parameters
        } else {
            schema = ["type": "object", "properties": .object(parameters)]
        }
        if !required.isEmpty || schema["required"] == nil {
            schema["required"] = .array(required.map { .string($0) })
        }

        self.init(
            schema: [
                "name": .string(name),
                "description": .string(description),
                "parameters": .object(schema),
            ],
            implementation: implementation
        )
    }

    /// Calls the tool with the given input.
    ///
    /// - Parameter input: The input parameters for the tool
    /// - Returns: The output of the tool operation
    /// - Throws: Any errors that occur during tool execution
    public func callAsFunction(_ input: Input) async throws -> Output {
        try await implementation(input)
    }
}
