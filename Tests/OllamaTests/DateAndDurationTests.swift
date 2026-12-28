import Foundation
import Testing

@testable import Ollama

@Suite
struct DateAndDurationTests {
    @Test(
        "Timestamps that Go writes",
        arguments: [
            // docs/api.md:691
            ("2023-12-12T14:13:43.416799Z", 1_702_390_423.416799),
            // docs/api.md:1378
            ("2025-05-10T08:06:48.639712648-07:00", 1_746_889_608.639712648),
            ("2024-02-29T00:00:00Z", 1_709_164_800),
            ("2000-02-29T23:59:59.5+05:30", 951_848_999.5),
            ("1970-01-01T00:00:00Z", 0),
            // The zero value of time.Time.
            ("0001-01-01T00:00:00Z", -62_135_596_800),
            // A model that stays in memory forever expires after the longest Go duration, 292 years.
            ("2319-04-08T23:59:59.999999999Z", 11_021_788_799.999999999),
            // ISO 8601 permits these offsets, and `ISO8601DateFormatter` reads them.
            ("2023-12-12T14:13:43+0800", 1_702_361_623),
            ("2023-12-12T14:13:43-08", 1_702_419_223),
        ] as [(String, TimeInterval)])
    func parsesTimestamp(text: String, seconds: TimeInterval) throws {
        let date = try #require(Date(rfc3339: text))

        #expect(abs(date.timeIntervalSince1970 - seconds) < 0.000_01)
        #expect(try Date(rfc3339: #require(date.rfc3339)) == date)
    }

    @Test(arguments: [
        "", "invalid", "2023-12-12", "2023-12-12T14:13:43", "2023-13-12T14:13:43Z",
        "2023-12-12T24:13:43Z", "2023-12-12T14:13:43.Z", "2023-12-12T14:13:43Zz",
        "2023-12-12T14:13:43+080", "2023-12-12T14:13:43+08:", "2023-12-12T14:13:43+08000",
        "+023-12-12T14:13:43Z", "2023-12-12T14:13:43.1e5Z", "2023-12-00T14:13:43Z",
        "2023-12-32T14:13:43Z", "2023-12-12T14:60:43Z", "2023-12-12T14:13:61Z",
        "2023-12-12T14:13:43+24:00", "2023-12-12T14:13:43+08:60",
        // Days that are not in the calendar.
        "2023-02-29T00:00:00Z", "1900-02-29T00:00:00Z", "2024-02-30T00:00:00Z", "2023-04-31T00:00:00Z",
        "2023-11-31T00:00:00+08:00",
        // In UTC, these years do not have four digits.
        "9999-12-31T23:59:59-00:01", "9999-12-31T23:59:60Z", "0000-01-01T00:00:00+00:01",
    ])
    func rejectsText(text: String) {
        #expect(Date(rfc3339: text) == nil)
    }

    @Test("The last days of months", arguments: [
        "2024-02-29", "2000-02-29", "2023-02-28", "2023-01-31", "2023-04-30", "2023-12-31",
    ])
    func acceptsLastDay(day: String) {
        #expect(Date(rfc3339: "\(day)T00:00:00Z")?.rfc3339 == "\(day)T00:00:00Z")
    }

    @Test("Text for the last moment of the last year")
    func acceptsLastNanosecond() throws {
        // Other systems use this date as their maximum. `Date` rounds it to the next year.
        for text in ["9999-12-31T23:59:59.999999999Z", "9999-12-31T23:59:59.9999999Z"] {
            let date = try #require(Date(rfc3339: text))
            let written = try #require(date.rfc3339)
            #expect(written.hasPrefix("9999-12-31T23:59:59.9999"))
            #expect(Date(rfc3339: written) == date)
        }
        #expect(Date(rfc3339: "0000-01-01T00:00:00Z")?.rfc3339 == "0000-01-01T00:00:00Z")
    }

    @Test
    func agreesWithFoundation() throws {
        let formatter = ISO8601DateFormatter()
        for day in stride(from: -800_000, through: 800_000, by: 97) {
            let date = Date(timeIntervalSinceReferenceDate: Double(day) * 86_400 + 12_345)
            // Foundation uses the Julian calendar for dates before October 15, 1582.
            guard date > Date(timeIntervalSince1970: -12_219_292_800) else { continue }

            #expect(date.rfc3339 == formatter.string(from: date))
            #expect(try Date(rfc3339: #require(date.rfc3339)) == date)
        }
    }

    @Test
    func writesFewestDigits() throws {
        for text in ["2023-12-12T14:13:43.416799Z", "2023-12-12T14:13:43.5Z", "2023-12-12T14:13:43Z"] {
            #expect(try #require(Date(rfc3339: text)).rfc3339 == text)
        }
    }

    @Test
    func keepsEveryDate() throws {
        for index in 0..<2_000 {
            let date = Date(timeIntervalSinceReferenceDate: 780_000_000.123_456_789 + Double(index) * 1.000_000_7)
            #expect(try Date(rfc3339: #require(date.rfc3339)) == date)
        }
    }

    @Test(
        "A date near 2001 can have more precision than nanoseconds",
        arguments: [
            (1234.5678901234, "2001-01-01T00:20:34.567890123Z"),
            (-1e-10, "2000-12-31T23:59:59.999999999Z"),
        ] as [(TimeInterval, String)])
    func writesNearestNanosecond(seconds: TimeInterval, text: String) {
        #expect(Date(timeIntervalSinceReferenceDate: seconds).rfc3339 == text)
    }

    private struct Response: Codable, Equatable {
        var date: Date
        var optionalDate: Date?
        var duration: Duration?
    }

    @Test
    func formatsDoNotDependOnStrategy() throws {
        let json = #"{"date":"2023-12-12T14:13:43.416799Z","duration":4883583458}"#
        let decoded = try JSONDecoder().decode(Response.self, from: Data(json.utf8))

        #expect(decoded.date == Date(rfc3339: "2023-12-12T14:13:43.416799Z"))
        #expect(decoded.optionalDate == nil)
        #expect(decoded.duration == .nanoseconds(4_883_583_458))

        for strategy in [JSONEncoder.DateEncodingStrategy.deferredToDate, .iso8601, .secondsSince1970] {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = strategy
            encoder.outputFormatting = .sortedKeys
            #expect(String(decoding: try encoder.encode(decoded), as: UTF8.self) == json)
        }
    }

    @Test
    func decodesOtherFormats() throws {
        let json = #"{"date":724083223.5,"optionalDate":"2023-12-12T14:13:43Z","duration":1.5e9}"#
        let decoded = try JSONDecoder().decode(Response.self, from: Data(json.utf8))

        #expect(decoded.date == Date(timeIntervalSinceReferenceDate: 724_083_223.5))
        #expect(decoded.optionalDate == Date(rfc3339: "2023-12-12T14:13:43Z"))
        #expect(decoded.duration == .milliseconds(1500))

        let fraction = try JSONDecoder().decode(
            Response.self, from: Data(#"{"date":0,"duration":1500.75}"#.utf8))
        #expect(fraction.duration == .nanoseconds(1501))

        for json in [#"{"date":"soon"}"#, #"{"date":724083223.5,"duration":1e40}"#] {
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(Response.self, from: Data(json.utf8))
            }
        }
    }

    @Test("A date that is not RFC 3339 uses the strategy of the decoder")
    func decodesDateWithStrategy() throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy/MM/dd HH:mm:ss"
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .formatted(formatter)

        let json = #"{"date":"2023/12/12 14:13:43","optionalDate":"2023-12-12T14:13:43Z"}"#
        let decoded = try decoder.decode(Response.self, from: Data(json.utf8))

        #expect(decoded.date == Date(rfc3339: "2023-12-12T14:13:43Z"))
        #expect(decoded.optionalDate == decoded.date)
    }

    @Test(
        "RFC 3339 has no text for these dates",
        arguments: [.infinity, -.infinity, .nan, 1e300, 252_423_993_600, -63_145_526_401] as [TimeInterval])
    func rejectsYearsWithoutFourDigits(seconds: TimeInterval) throws {
        let date = Date(timeIntervalSinceReferenceDate: seconds)
        #expect(date.rfc3339 == nil)
        #expect(throws: EncodingError.self) { try JSONEncoder().encode(Response(date: date)) }
        #expect(throws: EncodingError.self) {
            try JSONEncoder().encode(
                Response(date: Date(timeIntervalSinceReferenceDate: 0), optionalDate: date))
        }
    }

    @Test
    func writesFirstAndLastYear() {
        #expect(Date(timeIntervalSinceReferenceDate: -63_145_526_400).rfc3339 == "0000-01-01T00:00:00Z")
        #expect(Date(timeIntervalSinceReferenceDate: 252_423_993_599).rfc3339 == "9999-12-31T23:59:59Z")
    }

    @Test
    func encodesLongestDuration() throws {
        var response = Response(date: Date(timeIntervalSince1970: 0))
        response.duration = .nanoseconds(Int64.max)
        let data = try JSONEncoder().encode(response)
        #expect(try JSONDecoder().decode(Response.self, from: data) == response)

        response.duration = .nanoseconds(Int64.min)
        #expect(try JSONDecoder().decode(Response.self, from: JSONEncoder().encode(response)) == response)

        let durations: [Duration] = [
            .nanoseconds(Int64.max) + .nanoseconds(1), .nanoseconds(Int64.min) - .nanoseconds(1),
            .seconds(Int64.max), .seconds(Int64.min),
            // `Duration.components` stops the program for these durations.
            .seconds(Int64.max) + .seconds(1), .seconds(Int64.min) - .seconds(1),
        ]
        for duration in durations {
            response.duration = duration
            #expect(throws: EncodingError.self) { try JSONEncoder().encode(response) }
        }
    }

    @Test
    func decodesResponses() throws {
        let decoder = JSONDecoder()

        // docs/api.md:688-703
        let chat = try decoder.decode(
            Client.ChatResponse.self,
            from: Data(
                #"{"model":"llama3.2","created_at":"2023-12-12T14:13:43.416799Z","message":{"role":"assistant","content":"Hello! How are you today?"},"done":true,"total_duration":5191566416,"load_duration":2154458,"prompt_eval_count":26,"prompt_eval_duration":383809000,"eval_count":298,"eval_duration":4799921000}"#
                    .utf8))
        #expect(chat.createdAt == Date(rfc3339: "2023-12-12T14:13:43.416799Z"))
        #expect(chat.totalDuration == .nanoseconds(5_191_566_416))
        #expect(chat.evalDuration.map { $0 / .seconds(1) } == 4.799921)
        #expect(try decoder.decode(Client.ChatResponse.self, from: JSONEncoder().encode(chat)) == chat)
    }

    @Test(arguments: ["2023-12-12t14:13:43z", "2016-12-31T23:59:60Z", "2023-12-12 14:13:43Z"])
    func otherTimestamps(text: String) {
        #expect(Date(rfc3339: text) != nil)
    }
}
