import Foundation

extension Date {
    /// "3 minutes ago". Under a minute is "just now", as is a time a little ahead when another phone's clock
    /// runs fast.
    public func ago(
        _ presentation: RelativeFormatStyle.Presentation = .named, unitsStyle: RelativeFormatStyle.UnitsStyle = .wide, now: Date = Date()
    ) -> String {
        if (-300..<60).contains(now.timeIntervalSince(self)) { return "just now" }
        return formatted(.relative(presentation: presentation, unitsStyle: unitsStyle))
    }
}
