import Foundation

// `Int` has 32 bits on some models of Apple Watch,
// and the number of seconds from 2001 to 2070 needs more, so these functions use `Int64`.

extension Date {
    /// Creates a date from an RFC 3339 timestamp, such as `2025-01-01T12:00:00.123456789-08:00`.
    ///
    /// Go writes up to nine digits for the fraction of a second.
    /// `ISO8601DateFormatter` ignores the digits after the third one.
    ///
    /// The offset can also be `+0200` or `+02`, which ISO 8601 permits.
    init?(rfc3339 string: String) {
        var text = Substring(string)

        func integer(digits: Int) -> Int64? {
            let prefix = text.prefix(digits)
            guard prefix.utf8.count == digits, prefix.utf8.allSatisfy(Self.isDigit) else {
                return nil
            }
            text = text.dropFirst(digits)
            return Int64(prefix)
        }

        func skip(_ characters: Character...) -> Character? {
            guard let first = text.first, characters.contains(first) else { return nil }
            return text.removeFirst()
        }

        guard let year = integer(digits: 4), skip("-") != nil,
            let month = integer(digits: 2), (1...12).contains(month), skip("-") != nil,
            let day = integer(digits: 2), (1...31).contains(day), skip("T", "t", " ") != nil,
            let hour = integer(digits: 2), (0...23).contains(hour), skip(":") != nil,
            let minute = integer(digits: 2), (0...59).contains(minute), skip(":") != nil,
            let second = integer(digits: 2), (0...60).contains(second)
        else { return nil }

        var fraction = 0.0
        if skip(".") != nil {
            let digits = text.prefix { $0.utf8.allSatisfy(Self.isDigit) }
            guard !digits.isEmpty, let value = Double("0.\(digits)") else { return nil }
            fraction = value
            text = text.dropFirst(digits.count)
        }

        var offset: Int64 = 0
        if skip("Z", "z") == nil {
            guard let sign = skip("+", "-"),
                let hours = integer(digits: 2), (0...23).contains(hours)
            else { return nil }
            var minutes: Int64 = 0
            if skip(":") != nil || !text.isEmpty {
                guard let value = integer(digits: 2), (0...59).contains(value) else { return nil }
                minutes = value
            }
            offset = (hours * 60 + minutes) * (sign == "-" ? -60 : 60)
        }
        guard text.isEmpty else { return nil }

        let days = Self.days(year: year, month: month, day: day)
        // The calculation continues after the last day of a month, for example with March 1.
        guard Self.components(days: days).day == day else { return nil }
        let seconds = ((days * 24 + hour) * 60 + minute) * 60 + second - offset

        // An offset can give a year in UTC that a timestamp cannot represent.
        let start = Self.days(year: 0, month: 1, day: 1) * 86_400
        let end = Self.days(year: 10_000, month: 1, day: 1) * 86_400
        guard (start..<end).contains(seconds) else { return nil }
        // The sum can round up to the next second.
        self.init(timeIntervalSinceReferenceDate: min(Double(seconds) + fraction, Double(end).nextDown))
    }

    /// The date as an RFC 3339 timestamp in UTC,
    /// or `nil` if the year does not have four digits.
    ///
    /// The timestamp has the fewest digits that give the same date again.
    /// If nine digits are not sufficient, it has the nine digits that are nearest to the date.
    var rfc3339: String? {
        let whole = timeIntervalSinceReferenceDate.rounded(.down)
        let fraction = timeIntervalSinceReferenceDate - whole
        guard let seconds = Int64(exactly: whole) else { return nil }

        let (days, secondOfDay) = seconds.quotientAndRemainder(flooringBy: 86_400)
        let (year, month, day) = Self.components(days: days)
        guard (0...9999).contains(year) else { return nil }
        let start =
            "\(Self.pad(year, 4))-\(Self.pad(month, 2))-\(Self.pad(day, 2))"
            + "T\(Self.pad(secondOfDay / 3600, 2)):\(Self.pad(secondOfDay / 60 % 60, 2))"
            + ":\(Self.pad(secondOfDay % 60, 2))"

        guard fraction > 0 else { return "\(start)Z" }

        var scale = 1.0
        for digits in 1...9 {
            scale *= 10
            let value = (fraction * scale).rounded(.down)
            for candidate in [value, value + 1] where candidate < scale {
                let string = "\(start).\(Self.pad(Int64(candidate), digits))Z"
                if Date(rfc3339: string) == self { return string }
            }
        }
        let nanoseconds = min((fraction * scale).rounded(), scale - 1)
        return "\(start).\(Self.pad(Int64(nanoseconds), 9))Z"
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    private static func pad(_ value: Int64, _ length: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, length - digits.count)) + digits
    }

    /// The number of days from January 1, 2001 in the Gregorian calendar.
    ///
    /// The calculation starts a year in March, so that a leap day is the last day of a year.
    private static func days(year: Int64, month: Int64, day: Int64) -> Int64 {
        let year = month > 2 ? year : year - 1
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let leapDays =
            year.quotientAndRemainder(flooringBy: 4).quotient
            - year.quotientAndRemainder(flooringBy: 100).quotient
            + year.quotientAndRemainder(flooringBy: 400).quotient
        return year * 365 + leapDays + dayOfYear - 730_791
    }

    /// The year, month, and day for a number of days from January 1, 2001.
    private static func components(days: Int64) -> (year: Int64, month: Int64, day: Int64) {
        let (era, dayOfEra) = (days + 730_791).quotientAndRemainder(flooringBy: 146_097)
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shifted = (5 * dayOfYear + 2) / 153
        let month = shifted < 10 ? shifted + 3 : shifted - 9
        return (
            era * 400 + yearOfEra + (month > 2 ? 0 : 1), month,
            dayOfYear - (153 * shifted + 2) / 5 + 1
        )
    }
}

extension Int64 {
    fileprivate func quotientAndRemainder(
        flooringBy divisor: Int64
    ) -> (quotient: Int64, remainder: Int64) {
        let (quotient, remainder) = quotientAndRemainder(dividingBy: divisor)
        return remainder < 0 ? (quotient - 1, remainder + divisor) : (quotient, remainder)
    }
}
