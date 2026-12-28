import Foundation
import Testing

@testable import Ollama

@Suite
struct KeepAliveTests {
    @Test
    func testKeepAliveConvenienceInitializers() throws {
        #expect(KeepAlive.seconds(10) == .duration(.seconds(10)))
        #expect(KeepAlive.minutes(30) == .duration(.seconds(1800)))
        #expect(KeepAlive.hours(2) == .duration(.seconds(7200)))
    }

    @Test("Equal durations in different units")
    func equalDurations() {
        #expect(KeepAlive.seconds(60) == .minutes(1))
        #expect(KeepAlive.minutes(60) == .hours(1))
        #expect(Set([KeepAlive.seconds(3600), .minutes(60), .hours(1)]).count == 1)
    }

    /// Each string is valid for Go's `time.ParseDuration`, which api/types.go:1447-1454 uses.
    @Test(arguments: [
        (KeepAlive.seconds(60), "1m"),
        (.seconds(90), "90s"),
        (.minutes(90), "90m"),
        (.hours(24), "24h"),
        (.duration(.milliseconds(1500)), "1500000000ns"),
        (.duration(.nanoseconds(1)), "1ns"),
        (.duration(.nanoseconds(1_500_000_001)), "1500000001ns"),
        (.duration(Duration(secondsComponent: 0, attosecondsComponent: 1)), "1ns"),
        (.seconds(9_223_372_036), "9223372036s"),
    ])
    func formatsDuration(keepAlive: KeepAlive, text: String) {
        #expect(keepAlive.value == .string(text))
    }

    @Test(
        "Durations that Go cannot store",
        arguments: [KeepAlive.hours(.max), .minutes(.max), .seconds(.max), .seconds(9_223_372_037), .hours(.min)])
    func longDurations(keepAlive: KeepAlive) {
        #expect(keepAlive.value == .int(-1))
        #expect(!keepAlive.description.isEmpty)
    }

    @Test
    func testKeepAliveValueConversion() throws {
        // Test default
        let defaultKeepAlive: KeepAlive = .default
        let defaultValue = defaultKeepAlive.value
        #expect(defaultValue == nil)

        // Test none
        let none: KeepAlive = .none
        let noneValue = none.value
        if case .int(let val) = noneValue {
            #expect(val == 0)
        } else {
            Issue.record("Expected none to convert to .int(0)")
        }

        // Test forever
        let forever: KeepAlive = .forever
        let foreverValue = forever.value
        if case .int(let val) = foreverValue {
            #expect(val == -1)
        } else {
            Issue.record("Expected forever to convert to .int(-1)")
        }

        // Test duration
        let fiveMinutes: KeepAlive = .minutes(5)
        let fiveMinutesValue = fiveMinutes.value
        if case .string(let val) = fiveMinutesValue {
            #expect(val == "5m")
        } else {
            Issue.record("Expected 5 minutes to convert to .string(\"5m\")")
        }

        let tenSeconds: KeepAlive = .seconds(10)
        let tenSecondsValue = tenSeconds.value
        if case .string(let val) = tenSecondsValue {
            #expect(val == "10s")
        } else {
            Issue.record("Expected 10 seconds to convert to .string(\"10s\")")
        }

        let twoHours: KeepAlive = .hours(2)
        let twoHoursValue = twoHours.value
        if case .string(let val) = twoHoursValue {
            #expect(val == "2h")
        } else {
            Issue.record("Expected 2 hours to convert to .string(\"2h\")")
        }
    }

    @Test
    func testKeepAliveZeroDurations() throws {
        let none: KeepAlive = .none
        let zeroSeconds: KeepAlive = .seconds(0)
        let zeroMinutes: KeepAlive = .minutes(0)
        let zeroHours: KeepAlive = .hours(0)

        // Test value conversion
        if case .int(let val) = zeroSeconds.value {
            #expect(val == 0)
        } else {
            Issue.record("Expected 0 seconds to convert to .int(0)")
        }

        if case .int(let val) = zeroMinutes.value {
            #expect(val == 0)
        } else {
            Issue.record("Expected 0 minutes to convert to .int(0)")
        }

        if case .int(let val) = zeroHours.value {
            #expect(val == 0)
        } else {
            Issue.record("Expected 0 hours to convert to .int(0)")
        }

        // Test equality
        #expect(none.value == zeroSeconds.value)
        #expect(none.value == zeroMinutes.value)
        #expect(none.value == zeroHours.value)
    }

    @Test
    func testKeepAliveNegativeDurations() throws {
        let forever: KeepAlive = .forever
        let negativeSeconds: KeepAlive = .seconds(-5)
        let negativeMinutes: KeepAlive = .minutes(-5)
        let negativeHours: KeepAlive = .hours(-5)

        // Test value conversion
        if case .int(let val) = negativeSeconds.value {
            #expect(val == -1)
        } else {
            Issue.record("Expected negative seconds to convert to .int(-1)")
        }

        if case .int(let val) = negativeMinutes.value {
            #expect(val == -1)
        } else {
            Issue.record("Expected negative minutes to convert to .int(-1)")
        }

        if case .int(let val) = negativeHours.value {
            #expect(val == -1)
        } else {
            Issue.record("Expected negative hours to convert to .int(-1)")
        }

        // Test equality
        #expect(forever.value == negativeSeconds.value)
        #expect(forever.value == negativeMinutes.value)
        #expect(forever.value == negativeHours.value)
    }

    @Test
    func testKeepAliveDescription() throws {
        // Test default, none and forever
        let defaultKeepAlive: KeepAlive = .default
        #expect(defaultKeepAlive.description == "default")

        let none: KeepAlive = .none
        #expect(none.description == "none")

        let forever: KeepAlive = .forever
        #expect(forever.description == "forever")

        // Test duration descriptions (API format)
        let fiveMinutes: KeepAlive = .minutes(5)
        #expect(fiveMinutes.description == "5m")

        let tenSeconds: KeepAlive = .seconds(10)
        #expect(tenSeconds.description == "10s")

        let twoHours: KeepAlive = .hours(2)
        #expect(twoHours.description == "2h")

        #expect(KeepAlive.duration(.milliseconds(1500)).description == "1.5 seconds")
        #expect(KeepAlive.duration(.seconds(Int64.max)).description == "\(Int64.max)s")
    }

    @Test("`Duration.components` stops the program for these durations")
    func durationsOfMoreThan64Bits() {
        let duration = Duration.seconds(Int64.max) + .seconds(1)
        for duration in [duration, .zero - duration - duration] {
            #expect(KeepAlive.duration(duration).description == duration.description)
            #expect(KeepAlive.duration(duration).value == -1)
        }
        #expect(KeepAlive.duration(duration) > .hours(1))
    }

    @Test
    func testKeepAliveEquality() throws {
        // Test basic equality
        let default1: KeepAlive = .default
        let default2: KeepAlive = .default
        #expect(default1 == default2)

        let none1: KeepAlive = .none
        let none2: KeepAlive = .none
        #expect(none1 == none2)

        let forever1: KeepAlive = .forever
        let forever2: KeepAlive = .forever
        #expect(forever1 == forever2)

        // Test duration equality
        let fiveMinutes1: KeepAlive = .minutes(5)
        let fiveMinutes2: KeepAlive = .minutes(5)
        #expect(fiveMinutes1 == fiveMinutes2)

        // Test inequality
        #expect(default1 != none1)
        #expect(default1 != forever1)
        #expect(default1 != fiveMinutes1)
        #expect(none1 != forever1)
        #expect(none1 != fiveMinutes1)
        #expect(forever1 != fiveMinutes1)

        let tenMinutes: KeepAlive = .minutes(10)
        #expect(fiveMinutes1 != tenMinutes)
    }

    @Test
    func testKeepAliveHashable() throws {
        // Test Set behavior
        var keepAliveSet: Set<KeepAlive> = []
        keepAliveSet.insert(.default)
        keepAliveSet.insert(.default)  // Should not increase count
        keepAliveSet.insert(.none)
        keepAliveSet.insert(.none)  // Should not increase count
        keepAliveSet.insert(.forever)
        keepAliveSet.insert(.minutes(5))
        keepAliveSet.insert(.minutes(5))  // Should not increase count
        keepAliveSet.insert(.minutes(10))

        #expect(keepAliveSet.count == 5)
        #expect(keepAliveSet.contains(.default))
        #expect(keepAliveSet.contains(.none))
        #expect(keepAliveSet.contains(.forever))
        #expect(keepAliveSet.contains(.minutes(5)))
        #expect(keepAliveSet.contains(.minutes(10)))
    }

    @Test
    func testKeepAliveComparison() throws {
        let defaultKeepAlive: KeepAlive = .default
        let none: KeepAlive = .none
        let fiveMinutes: KeepAlive = .minutes(5)
        let tenMinutes: KeepAlive = .minutes(10)
        let oneHour: KeepAlive = .hours(1)
        let forever: KeepAlive = .forever

        // Test default is smallest
        #expect(defaultKeepAlive < none)
        #expect(defaultKeepAlive < fiveMinutes)
        #expect(defaultKeepAlive < tenMinutes)
        #expect(defaultKeepAlive < oneHour)
        #expect(defaultKeepAlive < forever)

        // Test none is second smallest
        #expect(none < fiveMinutes)
        #expect(none < tenMinutes)
        #expect(none < oneHour)
        #expect(none < forever)

        // Test duration comparisons
        #expect(fiveMinutes < tenMinutes)
        #expect(tenMinutes < oneHour)
        #expect(fiveMinutes < oneHour)

        // Test reflexivity
        #expect(!(defaultKeepAlive < defaultKeepAlive))
        #expect(!(none < none))
        #expect(!(fiveMinutes < fiveMinutes))
        #expect(!(forever < forever))
    }

    @Test
    func testKeepAliveSorting() throws {
        let values: [KeepAlive] = [
            .forever,
            .hours(2),
            .none,
            .minutes(30),
            .default,
            .minutes(5),
            .seconds(45),
        ]

        let sorted = values.sorted()

        // Expected order: default < none < seconds < minutes < hours < forever
        #expect(sorted[0] == .default)
        #expect(sorted[1] == .none)
        #expect(sorted[2] == .seconds(45))
        #expect(sorted[3] == .minutes(5))
        #expect(sorted[4] == .minutes(30))
        #expect(sorted[5] == .hours(2))
        #expect(sorted[6] == .forever)
    }

    @Test
    func testLargeDurations() throws {
        let largeSeconds: KeepAlive = .seconds(999999)
        let largeMinutes: KeepAlive = .minutes(99999)
        let largeHours: KeepAlive = .hours(9999)

        // Test value conversion
        if case .string(let val) = largeSeconds.value {
            #expect(val == "999999s")
        } else {
            Issue.record("Expected large seconds to convert properly")
        }

        if case .string(let val) = largeHours.value {
            #expect(val == "9999h")
        } else {
            Issue.record("Expected large hours to convert properly")
        }

        // Test comparison still works with large values
        #expect(largeSeconds < largeMinutes)  // seconds < minutes in total time
    }

    @Test
    func keepAliveOrder() {
        #expect(!(KeepAlive.forever < .minutes(5)))
        #expect(!(KeepAlive.forever < .none))
        #expect(!(KeepAlive.minutes(5) < .default))
        #expect(!(KeepAlive.none < .default))
        #expect(KeepAlive.hours(.min) < .hours(.max))
    }
}
