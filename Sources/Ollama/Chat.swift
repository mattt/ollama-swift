import struct Foundation.Data

/// Namespace for chat-related types and functionality.
public enum Chat {
    /// Represents a message in a chat conversation.
    public struct Message: Hashable, Sendable {
        /// The role of the message sender.
        ///
        /// A model can define other roles than the ones that have a constant.
        /// To use one, create it from its name, such as `Role(rawValue: "developer")`.
        public struct Role: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
            public let rawValue: String

            public init(rawValue: String) {
                self.rawValue = rawValue
            }

            public var description: String { rawValue }

            /// A system message.
            public static let system = Role(rawValue: "system")

            /// A message from the user.
            public static let user = Role(rawValue: "user")

            /// A message from the AI assistant.
            public static let assistant = Role(rawValue: "assistant")

            /// The result of calling a tool.
            public static let tool = Role(rawValue: "tool")
        }

        /// Represents a function that the model asks you to call
        public struct ToolCall: Hashable, Codable, Sendable {
            /// Represents the function details for a tool call
            public struct Function: Hashable, Codable, Sendable {
                /// The position of the call in the response, if provided by the server.
                ///
                /// The position continues to count through all objects of a streamed response.
                public var index: Int?

                /// The name of the function
                public var name: String

                /// The arguments passed to the function
                public var arguments: Value.Object

                /// Creates a function call.
                ///
                /// - Parameters:
                ///   - name: The name of the function.
                ///   - arguments: The arguments to pass to the function.
                public init(name: String, arguments: Value.Object) {
                    self.name = name
                    self.arguments = arguments
                }
            }

            /// The identifier of the tool call, if provided by the server.
            ///
            /// Pass this back as `toolCallID` on the matching ``Chat/Message/tool(_:images:toolName:toolCallID:)``
            /// message so the model can associate the result with the call.
            public var id: String?

            /// The function to be called
            public var function: Function

            public init(id: String? = nil, function: Function) {
                self.id = id
                self.function = function
            }
        }

        /// The role of the message sender.
        public var role: Role

        /// The content of the message.
        public var content: String

        /// Optional array of image data associated with the message.
        ///
        /// Models that support audio also accept WAV data.
        public var images: [Data]?

        /// Optional array of tool calls associated with the message
        public var toolCalls: [ToolCall]?

        /// The thinking process of the assistant when thinking is enabled
        public var thinking: String?

        /// The name of the tool that produced this message (for `tool` messages).
        public var toolName: String?

        /// The identifier of the tool call this message responds to (for `tool` messages).
        public var toolCallID: String?

        /// Creates a new chat message.
        ///
        /// Set the other properties after you create the message.
        ///
        /// - Parameters:
        ///   - role: The role of the message sender.
        ///   - content: The content of the message.
        public init(role: Role, content: String) {
            self.role = role
            self.content = content
        }

        /// Creates a system message.
        ///
        /// - Parameters:
        ///   - content: The content of the message.
        ///   - images: Optional array of image data associated with the message.
        /// - Returns: A new `Message` instance with the system role.
        public static func system(
            _ content: String,
            images: [Data]? = nil
        ) -> Message {
            var message = Message(role: .system, content: content)
            message.images = images
            return message
        }

        /// Creates a user message.
        ///
        /// - Parameters:
        ///   - content: The content of the message.
        ///   - images: Optional array of image data associated with the message.
        /// - Returns: A new `Message` instance with the user role.
        public static func user(
            _ content: String,
            images: [Data]? = nil
        ) -> Message {
            var message = Message(role: .user, content: content)
            message.images = images
            return message
        }

        /// Creates an assistant message.
        ///
        /// - Parameters:
        ///   - content: The content of the message.
        ///   - images: Optional array of image data associated with the message.
        ///   - toolCalls: Optional array of tool calls associated with the message.
        ///   - thinking: The thinking process of the assistant when thinking is enabled.
        /// - Returns: A new `Message` instance with the assistant role.
        public static func assistant(
            _ content: String,
            images: [Data]? = nil,
            toolCalls: [ToolCall]? = nil,
            thinking: String? = nil
        ) -> Message {
            var message = Message(role: .assistant, content: content)
            message.images = images
            message.toolCalls = toolCalls
            message.thinking = thinking
            return message
        }

        /// Creates a tool message.
        ///
        /// - Parameters:
        ///   - content: The content of the message.
        ///   - images: Optional array of image data that the tool produced.
        ///   - toolName: The name of the tool that produced the result.
        ///   - toolCallID: The ``ToolCall/id`` of the tool call this result responds to.
        /// - Returns: A new `Message` instance with the tool role.
        public static func tool(
            _ content: String,
            images: [Data]? = nil,
            toolName: String? = nil,
            toolCallID: String? = nil
        ) -> Message {
            var message = Message(role: .tool, content: content)
            message.images = images
            message.toolName = toolName
            message.toolCallID = toolCallID
            return message
        }
    }
}

// MARK: - Request Values

extension Chat.Message {
    /// The message as part of a request.
    var value: Value {
        var object: Value.Object = [
            "role": .string(role.rawValue),
            "content": .string(content),
        ]
        object["images"] = images.map { .array($0.map { .string($0.base64EncodedString()) }) }
        object["tool_calls"] = toolCalls.map { .array($0.map(\.value)) }
        object["thinking"] = thinking.map { .string($0) }
        object["tool_name"] = toolName.map { .string($0) }
        object["tool_call_id"] = toolCallID.map { .string($0) }
        return .object(object)
    }
}

extension Chat.Message.ToolCall {
    /// The tool call as part of a request.
    var value: Value {
        var object: Value.Object = [:]
        object["id"] = id.map { .string($0) }
        object["function"] = .object(function.value)
        return .object(object)
    }
}

extension Chat.Message.ToolCall.Function {
    /// The function call as part of a request.
    fileprivate var value: Value.Object {
        var object: Value.Object = [:]
        object["index"] = index.map { .int($0) }
        object["name"] = .string(name)
        object["arguments"] = .object(arguments)
        return object
    }
}

// MARK: - Codable

extension Chat.Message: Codable {
    private enum CodingKeys: String, CodingKey {
        case role
        case content
        case images
        case toolCalls = "tool_calls"
        case thinking
        case toolName = "tool_name"
        case toolCallID = "tool_call_id"
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        try container.encode(role, forKey: .role)
        try container.encode(content, forKey: .content)
        try container.encodeIfPresent(images, forKey: .images)
        try container.encodeIfPresent(toolCalls, forKey: .toolCalls)
        try container.encodeIfPresent(thinking, forKey: .thinking)
        try container.encodeIfPresent(toolName, forKey: .toolName)
        try container.encodeIfPresent(toolCallID, forKey: .toolCallID)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        role = try container.decode(Role.self, forKey: .role)
        // A message with only tool calls can have no content.
        content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        images = try container.decodeIfPresent([Data].self, forKey: .images)
        toolCalls = try container.decodeIfPresent([ToolCall].self, forKey: .toolCalls)
        thinking = try container.decodeIfPresent(String.self, forKey: .thinking)
        toolName = try container.decodeIfPresent(String.self, forKey: .toolName)
        toolCallID = try container.decodeIfPresent(String.self, forKey: .toolCallID)
    }
}
