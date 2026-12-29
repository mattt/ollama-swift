import Foundation
import Testing

@testable import Ollama

struct ValueTests {
    @Suite("Bool value conversions")
    struct BoolTests {
        @Test("Bool conversion in strict mode")
        func strict() {
            let cases = [
                (Value.bool(true), true),
                (Value.bool(false), false),
                (Value.int(1), nil),
                (Value.string("true"), nil),
            ]

            for (value, expected) in cases {
                #expect(Bool(value) == expected)
            }
        }

        @Suite("Bool conversion in non-strict mode")
        struct NonStrict {
            @Test("Bool conversion from numbers")
            func numbers() {
                let cases = [
                    (Value.int(1), true),
                    (Value.int(0), false),
                    (Value.int(2), nil),
                    (Value.double(1.0), true),
                    (Value.double(0.0), false),
                    (Value.double(0.5), nil),
                ]

                for (value, expected) in cases {
                    #expect(Bool(value, strict: false) == expected)
                }
            }

            @Test("Bool conversion from strings")
            func strings() {
                let cases = [
                    // True cases
                    (Value.string("true"), true),
                    (Value.string("t"), true),
                    (Value.string("yes"), true),
                    (Value.string("y"), true),
                    (Value.string("on"), true),
                    (Value.string("1"), true),

                    // False cases
                    (Value.string("false"), false),
                    (Value.string("f"), false),
                    (Value.string("no"), false),
                    (Value.string("n"), false),
                    (Value.string("off"), false),
                    (Value.string("0"), false),

                    // Nil cases
                    (Value.string("TRUE"), nil),
                    (Value.string("YES"), nil),
                    (Value.string("False"), nil),
                    (Value.string("No"), nil),
                    (Value.string("invalid"), nil),
                ]

                for (value, expected) in cases {
                    #expect(Bool(value, strict: false) == expected)
                }
            }
        }
    }

    @Suite("Int value conversions")
    struct IntTests {
        @Test("Int conversion in strict mode")
        func strict() {
            let cases = [
                (Value.int(42), 42),
                (Value.double(42.0), nil),
                (Value.string("42"), nil),
            ]

            for (value, expected) in cases {
                #expect(Int(value, strict: true) == expected)
            }
        }

        @Test("Int conversion in non-strict mode")
        func nonStrict() {
            let cases = [
                (Value.double(42.0), 42),
                (Value.double(42.5), nil),
                (Value.string("42"), 42),
                (Value.string("42.5"), nil),
                (Value.string("invalid"), nil),
            ]

            for (value, expected) in cases {
                #expect(Int(value, strict: false) == expected)
            }
        }
    }

    @Suite("Double value conversions")
    struct DoubleTests {
        @Test("Double conversion in strict mode")
        func strict() {
            let cases = [
                (Value.double(42.5), 42.5),
                (Value.int(42), 42.0),
                (Value.string("42.5"), nil),
            ]

            for (value, expected) in cases {
                #expect(Double(value, strict: true) == expected)
            }
        }

        @Test("Double conversion in non-strict mode")
        func nonStrict() {
            let cases = [
                (Value.string("42.5"), 42.5),
                (Value.string("42"), 42.0),
                (Value.string("invalid"), nil),
            ]

            for (value, expected) in cases {
                #expect(Double(value, strict: false) == expected)
            }
        }
    }

    @Suite("String value conversions")
    struct StringTests {
        @Test("String conversion in strict mode")
        func strict() {
            let cases = [
                (Value.string("hello"), "hello"),
                (Value.int(42), nil),
                (Value.double(42.5), nil),
                (Value.bool(true), nil),
            ]

            for (value, expected) in cases {
                #expect(String(value, strict: true) == expected)
            }
        }

        @Test("String conversion in non-strict mode")
        func nonStrict() {
            let cases = [
                (Value.int(42), "42"),
                (Value.double(42.5), "42.5"),
                (Value.bool(true), "true"),
                (Value.bool(false), "false"),
            ]

            for (value, expected) in cases {
                #expect(String(value, strict: false) == expected)
            }
        }
    }

    @Test("Null value conversions")
    func nullValues() {
        #expect(Bool(Value.null) == nil)
        #expect(Int(Value.null) == nil)
        #expect(Double(Value.null) == nil)
        #expect(String(Value.null) == nil)
    }

    @Test("Array value conversions")
    func arrayValues() {
        let array = Value.array([.bool(true)])
        #expect(Bool(array) == nil)
        #expect(Int(array) == nil)
        #expect(Double(array) == nil)
        #expect(String(array) == nil)
    }

    @Test("Object value conversions")
    func objectValues() {
        let object = Value.object(["key": .bool(true)])
        #expect(Bool(object) == nil)
        #expect(Int(object) == nil)
        #expect(Double(object) == nil)
        #expect(String(object) == nil)
    }

    @Test(
        "Text that looks like a data URL does not change",
        arguments: [
            "data:,hello world",
            "data: apples, oranges and pears",
            "data:text/plain;charset=utf-8,Hello%2C%20World%21",
            "data:image/png;base64,iVBORw0KGgo=",
        ])
    func dataURLText(text: String) throws {
        let value = try JSONDecoder().decode(Value.self, from: JSONEncoder().encode([text]))
        #expect(value == .array([.string(text)]))
        #expect(try Value(["content": text]).objectValue?["content"] == .string(text))
    }

    @Test("Values in standard collections keep the order of their objects")
    func testValueFromCollectionsOfValues() throws {
        let object: Value = ["zoom": 1, "area": 2, "mid": 3]

        let array = try Value([object, "text"])
        #expect(array.arrayValue?.first?.objectValue?.keys == ["zoom", "area", "mid"])

        let dictionary = try Value(["b": object, "a": nil])
        #expect(dictionary.objectValue?.keys == ["a", "b"])
        #expect(dictionary.objectValue?["b"]?.objectValue?.keys == ["zoom", "area", "mid"])

        #expect(try Value([Int]()) == .array([]))
        #expect(try Value([String: Int]()) == .object([:]))
        #expect(try Value([1, 2]) == [1, 2])
    }

    @Test("Data from a data URL")
    func dataFromDataURL() throws {
        let data = Data("Hello, World!".utf8)

        let decoded = try #require(Value.string("data:text/plain;base64,SGVsbG8sIFdvcmxkIQ==").dataValue)
        #expect(decoded.mimeType == "text/plain")
        #expect(decoded.1 == data)

        #expect(Value.data(mimeType: "text/plain", data).dataValue?.1 == data)
        #expect(Value.string("Hello, World!").dataValue == nil)
    }

    @Test
    func intAsDouble() {
        #expect(Value.int(1).doubleValue == 1)
    }

    @Test(arguments: ["42", "-1", "1.5", "true", "null", "1e3"])
    func textThatLooksLikeAnotherType(text: String) throws {
        let value = try JSONDecoder().decode(Value.self, from: Data("[\"\(text)\"]".utf8))
        #expect(value == .array([.string(text)]))
    }

    @Test(
        "Numbers that lose digits, as the documentation of `Value.double` describes",
        arguments: [
            ("9223372036854775807", .int(.max), "9223372036854775807"),
            ("9223372036854775809", .double(9_223_372_036_854_775_808), "9223372036854776000"),
            ("-9223372036854775809", .double(-9_223_372_036_854_775_808), "-9223372036854776000"),
            ("1e-400", .int(0), "0"),
            ("0.12345678901234567890", .double(0.12345678901234568), "0.12345678901234568"),
        ] as [(String, Value, String)])
    func numbersOutsideRange(json: String, value: Value, text: String) throws {
        let decoded = try JSONDecoder().decode(Value.self, from: Data(json.utf8))
        #expect(decoded == value)
        #expect(String(decoding: try decoded.jsonData, as: UTF8.self) == text)
    }

    @Test
    func rejectsNumberThatIsTooLarge() {
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Value.self, from: Data("1e400".utf8)) }
    }
}
