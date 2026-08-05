import Foundation

public extension Duration {
    /// Whole nanoseconds, saturating at `Int.max` instead of trapping so that
    /// absurdly large (user-configurable) durations can never crash the app.
    var wholeNanoseconds: Int {
        let (seconds, attoseconds) = components
        let (product, overflowed) = Int(seconds).multipliedReportingOverflow(by: 1_000_000_000)
        guard !overflowed else { return .max }
        let (total, overflowedAgain) = product.addingReportingOverflow(Int(attoseconds / 1_000_000_000))
        return overflowedAgain ? .max : total
    }

    var timeInterval: TimeInterval {
        Double(wholeNanoseconds) / 1_000_000_000
    }
}
