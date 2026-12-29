import Foundation
import Testing

@testable import Ollama

@Suite(.timeLimit(.minutes(1)))
struct OrderedObjectTests {
    @Test
    func keepsOrderOfLiteral() {
        let object: OrderedObject<Int> = ["z": 1, "a": 2, "m": 3]

        #expect(object.keys == ["z", "a", "m"])
        #expect(object.values == [1, 2, 3])
        #expect(object.map(\.key) == ["z", "a", "m"])
        #expect(object.count == 3)
        #expect(object[1].key == "a")
        #expect(object[1].value == 2)
    }

    @Test
    func changesValues() {
        var object: OrderedObject<Int> = ["z": 1, "a": 2]

        object["m"] = 3
        object["z"] = 4
        #expect(object.keys == ["z", "a", "m"])
        #expect(object["z"] == 4)

        object["a"] = nil
        object["missing"] = nil
        #expect(object.keys == ["z", "m"])
        #expect(object["a"] == nil)

        object["a"] = 5
        #expect(object.keys == ["z", "m", "a"])
    }

    @Test("An initializer keeps the order of a literal, which a dictionary does not have")
    func keepsOrderOfLiteralArgument() {
        #expect(OrderedObject(["z": 1, "a": 2, "m": 3]).keys == ["z", "a", "m"])
        #expect(OrderedObject<String?>(["z": "Z", "a": nil]).keys == ["z", "a"])
        #expect(Value.Object(["z": 1, "a": ["y": 1, "b": 2]]).keys == ["z", "a"])
        #expect(OrderedObject(["a": 1, "b": 2, "a": 3]) == ["a": 3, "b": 2])
        #expect(OrderedObject<Int>([:]).isEmpty)
    }

    @Test
    func sortsKeysOfDictionary() {
        let dictionary = ["z": 1, "a": 2, "m": 3]
        let object = OrderedObject(dictionary)

        #expect(object.keys == ["a", "m", "z"])
        #expect(object.dictionary == dictionary)
    }

    @Test
    func keepsOrderOfSequence() {
        #expect(OrderedObject([("z", 1), ("a", 2)]).keys == ["z", "a"])
        #expect(OrderedObject(zip(["z", "a"], [1, 2])).keys == ["z", "a"])
    }

    @Test
    func transformsValues() {
        var object: OrderedObject<Int> = ["z": 1, "a": 2, "m": 3]

        #expect(object.filter { $0.value != 2 }.keys == ["z", "m"])
        #expect(object.filter { $0.key == "a" }["a"] == 2)

        let texts = object.mapValues { "\($0)" }
        #expect(texts.keys == ["z", "a", "m"])
        #expect(texts.values == ["1", "2", "3"])

        let merged = object.merging(["y": 4, "a": 5]) { $0 * 10 + $1 }
        #expect(merged.keys == ["z", "a", "m", "y"])
        #expect(merged.values == [1, 25, 3, 4])

        #expect(object.removeValue(forKey: "z") == 1)
        #expect(object.removeValue(forKey: "z") == nil)
        #expect(object.keys == ["a", "m"])
    }

    @Test
    func keepsLastValueOfRepeatedKey() {
        let object: OrderedObject<Int> = ["a": 1, "b": 2, "a": 3]

        #expect(object.keys == ["a", "b"])
        #expect(object["a"] == 3)
    }

    @Test
    func equalityDependsOnOrder() {
        let object: OrderedObject<Int> = ["z": 1, "a": 2]
        let other: OrderedObject<Int> = ["a": 2, "z": 1]

        #expect(object == ["z": 1, "a": 2])
        #expect(object != other)
        #expect(object != ["z": 1, "a": 3])
        #expect(object != ["z": 1])
        #expect(object.dictionary == other.dictionary)
        #expect(Set([object, other, ["z": 1, "a": 2]]).count == 2)

        // The order of nested objects also has an effect.
        #expect(Value.object(["a": ["z": 1, "b": 2]]) != ["a": ["b": 2, "z": 1]])
        let requests: [Client.SystemOneRequest] = [["z": "Z", "a": "A"], ["a": "A", "z": "Z"]].map {
            .init(model: "m", state: "s", questions: ["q": .choice(instructions: "i", criteria: $0)])
        }
        #expect(Set(requests).count == 2)
    }

    @Test("The hash of an equal object does not depend on how a program created it")
    func hash() {
        var object: OrderedObject<Int> = ["x": 0, "z": 1, "a": 2]
        object["x"] = nil
        #expect(object == ["z": 1, "a": 2])
        #expect(object.hashValue == (["z": 1, "a": 2] as OrderedObject<Int>).hashValue)
    }

    @Test
    func description() {
        #expect(OrderedObject<Int>().description == "[:]")
        #expect((["b": 1, "a": 2] as OrderedObject<Int>).description == #"["b": 1, "a": 2]"#)
    }

    @Test
    func keepsKeysWithoutValue() throws {
        var object: OrderedObject<String?> = ["a": nil, "b": "B"]
        #expect(object.keys == ["a", "b"])

        object.updateValue(nil, forKey: "c")
        #expect(object.keys == ["a", "b", "c"])

        let decoded = try JSONDecoder().decode(
            OrderedObject<String?>.self, from: JSONEncoder().encode(object))
        #expect(decoded == object)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct JSONKeyOrderTests {
    /// Decodes a value in the way that the client does.
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        let data = Data(json.utf8)
        let decoder = JSONDecoder()
        decoder.userInfo[JSONKeyOrder.userInfoKey] = JSONKeyOrder(data)
        return try decoder.decode(type, from: data)
    }

    @Test(arguments: [
        "{}", #"{"z":1,"a":2}"#,
        #"{"z":{"y":[1,{"x":[],"b":{}},[{"w":null,"c":true}]],"d":"text"},"a":-1.5}"#,
        #"[{"b":1,"a":2},"}{][,:",{"d":"\"","c":"\\"},[]]"#,
        #"{"zoë":1,"日本語":2,"👩‍👩‍👧‍👦":3," ":4,"":5}"#,
    ])
    func keepsOrder(json: String) throws {
        let value = try decode(Value.self, json)
        #expect(String(decoding: try value.jsonData, as: UTF8.self) == json)
    }

    @Test
    func readsWhitespaceAndEscapes() throws {
        let json = """
             { "z\\n" : [ 1 , 2 ] ,\r\n\t"\\u00eb\\ud83d\\ude00\\"" : { "b" : 1 , "a" : 2 } , "a\\/" : 0 }

            """
        let object = try decode(Value.Object.self, json)

        #expect(object.keys == ["z\n", "ë😀\"", "a/"])
        #expect(object["ë😀\""]?.objectValue?.keys == ["b", "a"])
    }

    @Test("A proxy can add a byte order mark before the text")
    func readsByteOrderMark() throws {
        let object = try decode(Value.Object.self, "\u{FEFF}" + #"{"z":{"y":1,"b":2},"a":3}"#)
        #expect(object.keys == ["z", "a"])
        #expect(object["z"]?.objectValue?.keys == ["y", "b"])
    }

    @Test
    func acceptsRepeatedKeys() throws {
        #expect(try decode(Value.Object.self, #"{"z":1,"a":2,"z":1}"#).keys == ["z", "a"])
        // The two spellings of the letter are the same `String`.
        #expect(try decode(Value.Object.self, #"{"z":1,"\u00e9":2,"e\u0301":2}"#).keys == ["z", "é"])
    }

    @Test(
        "The order and the values come from the same object if a key is repeated",
        arguments: [
            #"{"a":{"z":1,"b":2},"a":{"b":3,"z":4}}"#,
            #"{"a":{"z":1,"b":2},"a":{"b":3,"z":4},"a":{"b":5,"z":6}}"#,
            #"{"a":{"z":{"y":1,"c":2},"b":2},"a":{"b":3,"z":{"c":4,"y":5}}}"#,
            #"{"a":{"z":1,"b":2},"a":3}"#, #"{"a":3,"a":{"z":1,"b":2}}"#,
            #"{"a":[{"z":1,"b":2}],"a":[{"b":3,"z":4}]}"#,
        ])
    func usesOneOfRepeatedKeys(json: String) throws {
        struct Object: Decodable { let a: Value }

        // Each member of the text, as an object with one key.
        let members = json.dropFirst().dropLast().split(separator: #","a":"#)
            .map { "{" + ($0.hasPrefix(#""a":"#) ? "" : #""a":"#) + $0 + "}" }
        let expected = try members.map { try decode(Value.self, $0) }
        #expect(expected.contains(try decode(Value.self, json)))
        #expect(expected.map { $0.objectValue?["a"] }.contains(try decode(Object.self, json).a))
    }

    @Test("Random objects keep their order")
    func randomObjects() throws {
        func random(depth: Int) -> Value {
            switch Int.random(in: 0..<(depth > 0 ? 7 : 4)) {
            case 0: return .int(.random(in: -5...5))
            case 1: return .string(String(["{", "}", "\"", "\\", "a", "é", "[", ","].shuffled().joined()))
            case 2: return .null
            case 3: return .double(0.5)
            case 4: return .array((0..<Int.random(in: 0..<4)).map { _ in random(depth: depth - 1) })
            default:
                return .object(
                    Value.Object(
                        (0..<Int.random(in: 0..<6)).map { _ in
                            (String(["k", "\"", "\\", "é", ":", "}"].shuffled().prefix(3).joined()),
                             random(depth: depth - 1))
                        }))
            }
        }

        for _ in 0..<500 {
            let value = random(depth: 5)
            let json = String(decoding: try value.jsonData, as: UTF8.self)
            let decoded = try decode(Value.self, json)
            #expect(String(decoding: try decoded.jsonData, as: UTF8.self) == json)
        }
    }

    @Test("An object that a program decodes has its keys in alphabetical order")
    func sortsKeysWithoutOrder() throws {
        let json = #"{"z":1,"a":{"y":1,"b":2}}"#
        let object = try JSONDecoder().decode(Value.Object.self, from: Data(json.utf8))

        #expect(object.keys == ["a", "z"])
        #expect(object["a"]?.objectValue?.keys == ["b", "y"])
    }

    /// Creates a value with the given number of objects or arrays, one in the other.
    private static func nested(_ levels: Int, kind: String) -> Value {
        (0..<levels).reduce(1) { value, _ in kind == "object" ? ["a": value] : [value] }
    }

    private static func text(_ levels: Int, kind: String) -> String {
        let (open, close) = kind == "object" ? (#"{"a":"#, "}") : ("[", "]")
        return String(repeating: open, count: levels) + "1" + String(repeating: close, count: levels)
    }

    /// The thread of a task has a small stack, so an unlimited depth stops the program.
    /// `JSONDecoder` accepts up to 512 levels.
    @Test("An app cannot use a value with too many levels", arguments: ["object", "array"])
    func limitsDepthOfValues(kind: String) async throws {
        try await Task.detached {
            let text = Self.text(80, kind: kind)
            let value = try JSONDecoder().decode(Value.self, from: Data(text.utf8))
            #expect(value == Self.nested(80, kind: kind))
            #expect(String(decoding: try JSONEncoder().encode(value), as: UTF8.self) == text)
            #expect(String(decoding: try value.jsonData, as: UTF8.self) == text)
            #expect(try PropertyListDecoder().decode([Value].self, from: PropertyListEncoder().encode([
                Self.nested(79, kind: kind)
            ])).count == 1)

            for levels in [81, 490] {
                let value = Self.nested(levels, kind: kind)
                let data = Data(Self.text(levels, kind: kind).utf8)
                #expect(throws: DecodingError.self) { try JSONDecoder().decode(Value.self, from: data) }
                #expect(throws: DecodingError.self) {
                    try JSONDecoder().decode([String: Value].self, from: Data(#"{"a":"#.utf8) + data + Data("}".utf8))
                }
                #expect {
                    try JSONDecoder().decode(SystemOne.Content.self, from: data)
                } throws: {
                    "\($0)".contains("too many levels")
                }
                #expect(throws: EncodingError.self) { try JSONEncoder().encode(value) }
                #expect(throws: EncodingError.self) { try JSONEncoder().encode(["a": value]) }
                #expect(throws: EncodingError.self) { try Value(["a": ["b": value]]) }
            }
        }.value
    }

    @Test("A request with too many levels", arguments: ["object", "array"])
    func limitsDepthOfRequest(kind: String) async throws {
        let server = StubServer(
            .json(#"{"model":"m","created_at":"2025-01-01T00:00:00Z","response":"","done":true}"#))
        let client = server.client()
        try await Task.detached {
            // The request is the first level.
            _ = try await client.generate(model: "m", prompt: "", format: Self.nested(79, kind: kind))
            #expect(server.requests.count == 1)

            for levels in [80, 490] {
                let value = Self.nested(levels, kind: kind)
                let tool = Tool<String, String>(schema: ["parameters": value]) { $0 }
                let message = Chat.Message.assistant(
                    "", toolCalls: [.init(function: .init(name: "f", arguments: ["a": value]))])
                let requests: [() async throws -> Void] = [
                    { _ = try await client.generate(model: "m", prompt: "", format: value) },
                    { _ = try await client.chat(model: "m", messages: [message]) },
                    { _ = try await client.chat(model: "m", messages: [], tools: [tool]) },
                    { for try await _ in client.generateStream(model: "m", prompt: "", options: ["a": value]) {} },
                ]
                for request in requests {
                    let error = await #expect(throws: Client.Error.self) { try await request() }
                    #expect(error?.code == .invalidRequest)
                    #expect(error?.message.contains("too many levels") == true)
                }
            }
        }.value
        #expect(server.requests.count == 1)
    }

    @Test("A response with too many levels", arguments: ["object", "array"])
    func limitsDepthOfResponse(kind: String) async throws {
        func response(levels: Int) -> StubServer.Response {
            .json(
                #"{"model":"m","created_at":"2025-01-01T00:00:00Z","message":{"role":"assistant","content":"","tool_calls":[{"function":{"name":"f","arguments":{"z":{"y":1,"b":2}}}},{"function":{"name":"f","arguments":{"a":\#(Self.text(levels, kind: kind))}}}]},"done":true}"#
            )
        }

        // The response, message, tool_calls, call, function, and arguments are the other six levels.
        let message = try await StubServer(response(levels: 58)).client()
            .chat(model: "m", messages: []).message
        #expect(message.toolCalls?.first?.function.arguments["z"]?.objectValue?.keys == ["y", "b"])
        #expect(message.toolCalls?.last?.function.arguments["a"] == Self.nested(58, kind: kind))

        // An app can send each response back, and save it in its own objects.
        _ = try await StubServer(response(levels: 1)).client().chat(model: "m", messages: [message])
        let saved = [["conversations": [["messages": message]]]]
        let decoded = try JSONDecoder().decode(type(of: saved), from: JSONEncoder().encode(saved))
        #expect(decoded[0]["conversations"]?[0]["messages"]?.toolCalls?.last == message.toolCalls?.last)

        for levels in [59, 490] {
            let error = await #expect(throws: Client.Error.self) {
                try await StubServer(response(levels: levels)).client().chat(model: "m", messages: [])
            }
            #expect(error?.code == .decodingFailed)
            #expect(error?.message.contains("too many levels") == true)
        }
    }

    @Test("The levels below the limit do not change the order of other objects")
    func skipsDeepLevels() {
        // Each of the 200 objects has two levels, and a string that contains a bracket.
        let nested =
            String(repeating: #"[{"a":"]","c":"#, count: 200) + "1"
            + String(repeating: "}]", count: 200)
        let order = JSONKeyOrder(Data(#"{"z":\#(nested),"y":{"d":1,"c":2}}"#.utf8))

        #expect(order.keys(at: []) == ["z", "y"])
        #expect(order.keys(at: [Key("y")]) == ["d", "c"])
        #expect(order.keys(at: [Key("z"), Key(0)]) == ["a", "c"])

        func path(objects: Int) -> [Key] {
            [Key("z")] + (1..<objects).flatMap { _ in [Key(0), Key("c")] } + [Key(0)]
        }
        #expect(order.keys(at: path(objects: 30)) == ["a", "c"])
        #expect(order.keys(at: path(objects: 200)) == nil)
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int?

        init(_ index: Int) { (stringValue, intValue) = ("Index \(index)", index) }
        init(_ key: String) { stringValue = key }
        init?(stringValue: String) { self.init(stringValue) }
        init?(intValue: Int) { self.init(intValue) }
    }

    @Test(arguments: ["", "{", #"{"a"#, #"{"a":"\"#, "[", "}", #"{1:2}"#, "[1,2", #""text"#, "[}", #"{"a":}"#])
    func ignoresInvalidText(json: String) {
        #expect(JSONKeyOrder(Data(json.utf8)).keys(at: []) == nil)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ValueJSONTests {
    private func json(_ value: Value) throws -> String {
        String(decoding: try value.jsonData, as: UTF8.self)
    }

    @Test
    func keepsOrderOfKeys() throws {
        let value: Value = ["z": ["y": 1, "b": [["x": true, "c": nil]]], "a": "text"]

        #expect(try json(value) == #"{"z":{"y":1,"b":[{"x":true,"c":null}]},"a":"text"}"#)
    }

    @Test(arguments: [
        (Value.int(.max), "9223372036854775807"),
        (.int(.min), "-9223372036854775808"),
        (.double(1250), "1250"),
        (.double(-0.0), "-0"),
        (.double(9_007_199_254_740_992), "9007199254740992"),
        (.double(0.1), "0.1"),
        // Go writes an exponent for a number that is less than 1e-6, or 1e21 or more.
        (.double(0.00005), "0.00005"),
        (.double(-1.25e-6), "-0.00000125"),
        (.double(9.99e-7), "9.99e-7"),
        (.double(-2.5e-17), "-2.5e-17"),
        (.double(1e20), "100000000000000000000"),
        (.double(-1.2345678901234568e20), "-123456789012345680000"),
        (.double(1e21), "1e+21"),
        (.double(1e300), "1e+300"),
        (.array([]), "[]"),
        (.object([:]), "{}"),
        (.data(mimeType: "text/plain", Data("Hi".utf8)), #""data:text/plain;base64,SGk=""#),
    ])
    func writesValue(value: Value, text: String) throws {
        #expect(try json(value) == text)
    }

    @Test
    func keepsEveryNumber() throws {
        for exponent in -30...30 {
            for digits in [1, 1.5, 9.007199254740993, 1.2345678901234567, 9.999999999999998] {
                let number = digits * pow(10, Double(exponent))
                #expect(Double(try json(.double(number))) == number)
            }
        }
    }

    @Test
    func escapesStrings() throws {
        let text = (0...0x7F).map { String(UnicodeScalar(UInt8($0))) }.joined()
        let strings = [text, "\u{2028}\u{2029}", "Zoë 👩‍👩‍👧‍👦 \r\n", #"\u0041 \" /"#, "\u{FFFF}"]

        for string in strings {
            let data = try Value.object([string: .string(string)]).jsonData
            #expect(try JSONDecoder().decode([String: String].self, from: data) == [string: string])
        }
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func rejectsNumbersOutsideJSON(number: Double) throws {
        let error = #expect(throws: Client.Error.self) {
            try Value.array([.double(number)]).jsonData
        }
        #expect(error?.code == .invalidRequest)
    }
}

/// Ollama gives these objects to the model in the order of the request.
@Suite(.timeLimit(.minutes(1)))
struct RequestOrderTests {
    /// The number of keys makes it improbable that a random order is the correct order.
    private static let keys = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]

    /// docs/api.md:688-703, without the metrics.
    private static func chatServer() -> StubServer {
        StubServer(
            .json(
                #"{"model":"llama3.2","created_at":"2023-12-12T14:13:43.416799Z","message":{"role":"assistant","content":"Hello!"},"done":true}"#
            ))
    }

    @Test
    func toolParameters() async throws {
        let server = Self.chatServer()
        let tool = Tool<[String: String], String>(
            name: "tool",
            description: "A tool",
            parameters: Value.Object(Self.keys.map { ($0, ["type": "string"]) }),
            required: Self.keys
        ) { _ in "" }
        _ = try await server.client().chat(model: "llama3.2", messages: [.user("Hi")], tools: [tool])

        let properties = Self.keys.map { #""\#($0)":{"type":"string"}"# }.joined(separator: ",")
        #expect(try server.request().text.contains(#""properties":{\#(properties)}"#))
    }

    /// Ollama sends the arguments in the order that the model wrote them (api/types.go:229),
    /// and a model reads them again in the order of the next request.
    @Test("The arguments of a tool call keep their order from a response to the next request")
    func toolCallArgumentsFromResponse() async throws {
        let arguments = Self.keys.map { #""\#($0)":0.00005"# }.joined(separator: ",")
        let call = #"{"id":"call_1","function":{"index":0,"name":"tool","arguments":{\#(arguments)}}}"#
        let server = StubServer(
            .json(
                #"{"model":"llama3.2","created_at":"2023-12-12T14:13:43.416799Z","message":{"role":"assistant","content":"","tool_calls":[\#(call)]},"done":true}"#
            ))
        let client = server.client()
        let response = try await client.chat(model: "llama3.2", messages: [.user("Hi")])
        _ = try await client.chat(model: "llama3.2", messages: [.user("Hi"), response.message])

        #expect(response.message.toolCalls?.first?.function.arguments.keys == Self.keys)
        #expect(try #require(server.requests.last).text.contains(#""arguments":{\#(arguments)}"#))

        for try await response in client.chatStream(model: "llama3.2", messages: [.user("Hi")]) {
            #expect(response.message.toolCalls?.first?.function.arguments.keys == Self.keys)
        }
    }

    @Test
    func toolCallArguments() async throws {
        let server = Self.chatServer()
        let call = Chat.Message.ToolCall(
            function: .init(
                name: "tool", arguments: Value.Object(Self.keys.map { ($0, .string($0)) })))
        _ = try await server.client().chat(
            model: "llama3.2", messages: [.assistant("", toolCalls: [call])])

        let arguments = Self.keys.map { #""\#($0)":"\#($0)""# }.joined(separator: ",")
        #expect(try server.request().text.contains(#""arguments":{\#(arguments)}"#))
    }

    @Test
    func systemOne() async throws {
        let server = StubServer(
            // api/types.go:770-784, without answers.
            .json(
                #"{"model":"nimble","answers":{},"usage":{"input_tokens":1,"output_tokens":1}}"#))
        _ = try await server.client().systemOne(
            model: "nimble",
            state: .object(Value.Object(Self.keys.map { ($0, .string($0)) })),
            questions: OrderedObject(
                Self.keys.map { key in
                    (
                        key,
                        .choice(
                            instructions: "Choose",
                            criteria: OrderedObject(Self.keys.map { ($0, nil) }))
                    )
                })
        )

        let state = Self.keys.map { #""\#($0)":"\#($0)""# }.joined(separator: ",")
        let criteria = Self.keys.map { #""\#($0)":null"# }.joined(separator: ",")
        let questions = Self.keys.map {
            #""\#($0)":{"type":"choice","instructions":"Choose","criteria":{\#(criteria)}}"#
        }.joined(separator: ",")
        #expect(
            try server.request().text
                == #"{"model":"nimble","state":{\#(state)},"questions":{\#(questions)}}"#)
    }
}
