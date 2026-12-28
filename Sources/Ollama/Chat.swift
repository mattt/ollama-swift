import struct Foundation.Data
import struct Foundation.Date
import struct Foundation.TimeInterval

/// Namespace for chat-related types and functionality.
public enum Chat {
    /// Represents a message in a chat conversation.
    public struct Message: Hashable, Sendable {
        /// The role of the message sender.
        public enum Role: String, Hashable, CaseIterable, Codable, Sendable {
            /// A system message.
            case system

            /// A message from the user.
            case user

            /// A message from the AI assistant.
            case assistant

            /// The result of calling a tool.
            case tool
        }

        /// Represents a function call made by a tool
        public struct ToolCall: Hashable, Codable, Sendable {
            /// Represents the function details for a tool call
            public struct Function: Hashable, Codable, Sendable {
                /// The name of the function
                public let name: String

                /// The arguments passed to the function
                public let arguments: Value.Object

                public init(name: String, arguments: Value.Object) {
                    self.name = name
                    self.arguments = arguments
                }
            }

            /// The identifier of the tool call, if provided by the server.
            ///
            /// Pass this back as `toolCallID` on the matching ``Chat/Message/tool(_:toolName:toolCallID:)``
            /// message so the model can associate the result with the call.
            public let id: String?

            /// The function to be called
            public let function: Function

            public init(id: String? = nil, function: Function) {
                self.id = id
                self.function = function
            }
        }

        /// The role of the message sender.
        public let role: Role

        /// The content of the message.
        public let content: String

        /// Optional array of image data associated with the message.
        public let images: [Data]?

        /// Optional array of tool calls associated with the message
        public let toolCalls: [ToolCall]?

        /// The thinking process of the assistant when thinking is enabled
        public let thinking: String?

        /// The name of the tool that produced this message (for `tool` messages).
        public let toolName: String?

        /// The identifier of the tool call this message responds to (for `tool` messages).
        public let toolCallID: String?

        /// Creates a new chat message.
        ///
        /// - Parameters:
        ///   - role: The role of the message sender.
        ///   - content: The content of the message.
        ///   - images: Optional array of image data associated with the message.
        ///   - toolCalls: Optional array of tool calls associated with the message.
        ///   - thinking: The thinking process of the assistant when thinking is enabled.
        ///   - toolName: The name of the tool that produced this message.
        ///   - toolCallID: The identifier of the tool call this message responds to.
        private init(
            role: Role,
            content: String,
            images: [Data]? = nil,
            toolCalls: [ToolCall]? = nil,
            thinking: String? = nil,
            toolName: String? = nil,
            toolCallID: String? = nil
        ) {
            self.role = role
            self.content = content
            self.images = images
            self.toolCalls = toolCalls
            self.thinking = thinking
            self.toolName = toolName
            self.toolCallID = toolCallID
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
            return Message(
                role: .system,
                content: content,
                images: images
            )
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
            return Message(
                role: .user,
                content: content,
                images: images
            )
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
            return Message(
                role: .assistant,
                content: content,
                images: images,
                toolCalls: toolCalls,
                thinking: thinking
            )
        }

        /// Creates a tool message.
        ///
        /// - Parameters:
        ///   - content: The content of the message.
        ///   - toolName: The name of the tool that produced the result.
        ///   - toolCallID: The ``ToolCall/id`` of the tool call this result responds to.
        /// - Returns: A new `Message` instance with the tool role.
        public static func tool(
            _ content: String,
            toolName: String? = nil,
            toolCallID: String? = nil
        ) -> Message {
            return Message(
                role: .tool,
                content: content,
                toolName: toolName,
                toolCallID: toolCallID
            )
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
        object["function"] = [
            "name": .string(function.name),
            "arguments": .object(function.arguments),
        ]
        return .object(object)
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
        content = try container.decode(String.self, forKey: .content)
        images = try container.decodeIfPresent([Data].self, forKey: .images)
        toolCalls = try container.decodeIfPresent([ToolCall].self, forKey: .toolCalls)
        thinking = try container.decodeIfPresent(String.self, forKey: .thinking)
        toolName = try container.decodeIfPresent(String.self, forKey: .toolName)
        toolCallID = try container.decodeIfPresent(String.self, forKey: .toolCallID)
    }
}
