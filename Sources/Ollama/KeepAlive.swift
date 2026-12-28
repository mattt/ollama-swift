import Foundation

/// Controls how long a model will stay loaded into memory following a request.
public enum KeepAlive: Hashable, Sendable, Comparable {
    /// Use the default of the server.
    ///
    /// If the model is in memory, the server keeps the value of an earlier request.
    case `default`

    /// Unload the model immediately after the request.
    case none

    /// Keep the model loaded for a specific duration.
    ///
    /// Zero has the effect of ``none``, and a negative duration has the effect of ``forever``.
    case duration(Duration)

    /// Keep the model loaded indefinitely.
    case forever

    /// Converts the KeepAlive enum to a Value for API requests.
    var value: Value? {
        switch self {
        case .default:
            return nil
        case .none:
            return .int(0)
        case .forever:
            return .int(-1)
        case .duration(let duration):
            if duration == .zero {
                return .int(0)
            }
            // Go stores a duration as a 64-bit number of nanoseconds, which is about 292 years.
            guard duration > .zero, let nanoseconds = duration.nanoseconds, nanoseconds < .max else {
                return .int(-1)
            }
            return .string(Self.format(duration) ?? "\(max(nanoseconds, 1))ns")
        }
    }

    /// Formats a duration as Go does, in the largest unit that gives a whole number,
    /// or returns `nil` if the duration has a fraction of a second.
    private static func format(_ duration: Duration) -> String? {
        // The property `components` stops the program for more seconds than 64 bits can represent.
        guard (Duration.seconds(Int64.min)...(.seconds(Int64.max))).contains(duration) else { return nil }
        let (seconds, attoseconds) = duration.components
        guard attoseconds == 0 else { return nil }
        if seconds % 3600 == 0 { return "\(seconds / 3600)h" }
        if seconds % 60 == 0 { return "\(seconds / 60)m" }
        return "\(seconds)s"
    }
}

// MARK: - Convenience Initializers

extension KeepAlive {
    /// Creates a KeepAlive value for the specified number of seconds.
    /// - Parameter seconds: The number of seconds to keep the model loaded.
    ///   Zero has the effect of ``none``, and a negative number has the effect of ``forever``.
    /// - Returns: A KeepAlive value with the specified duration.
    public static func seconds(_ seconds: Int) -> KeepAlive {
        .duration(.seconds(seconds))
    }

    /// Creates a KeepAlive value for the specified number of minutes.
    /// - Parameter minutes: The number of minutes to keep the model loaded.
    ///   Zero has the effect of ``none``, and a negative number has the effect of ``forever``.
    /// - Returns: A KeepAlive value with the specified duration.
    public static func minutes(_ minutes: Int) -> KeepAlive {
        .seconds(minutes, multipliedBy: 60)
    }

    /// Creates a KeepAlive value for the specified number of hours.
    /// - Parameter hours: The number of hours to keep the model loaded.
    ///   Zero has the effect of ``none``, and a negative number has the effect of ``forever``.
    /// - Returns: A KeepAlive value with the specified duration.
    public static func hours(_ hours: Int) -> KeepAlive {
        .seconds(hours, multipliedBy: 3600)
    }

    private static func seconds(_ value: Int, multipliedBy factor: Int) -> KeepAlive {
        let (seconds, overflow) = value.multipliedReportingOverflow(by: factor)
        return .seconds(overflow ? (value < 0 ? .min : .max) : seconds)
    }
}

// MARK: - Comparable

extension KeepAlive {
    public static func < (lhs: KeepAlive, rhs: KeepAlive) -> Bool {
        switch (lhs, rhs) {
        // Equal cases always return false
        case (.default, .default):
            return false
        case (.none, .none):
            return false
        case (.forever, .forever):
            return false

        // Default is less than everything except itself
        case (.default, _):
            return true
        case (_, .default):
            return false

        // None is less than forever and duration, but greater than default
        case (.none, .forever), (.none, .duration):
            return true
        case (.none, _):
            return false

        // Forever is greater than everything except itself
        case (.forever, _):
            return false
        case (_, .forever):
            return true

        // Duration cases compare their durations
        case (.duration(let lhsDuration), .duration(let rhsDuration)):
            return lhsDuration < rhsDuration

        // Duration is greater than none
        case (.duration, .none):
            return false

        // Everything else is greater than none
        case (_, .none):
            return true
        }
    }
}

// MARK: - CustomStringConvertible

extension KeepAlive: CustomStringConvertible {
    public var description: String {
        switch self {
        case .default:
            return "default"
        case .none:
            return "none"
        case .forever:
            return "forever"
        case .duration(let duration):
            return Self.format(duration) ?? duration.description
        }
    }
}
