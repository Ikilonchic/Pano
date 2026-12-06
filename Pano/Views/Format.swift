import Foundation

enum Format {
    static func number(_ value: Double, _ digits: Int = 1) -> String {
        value.formatted(.number.precision(.fractionLength(digits)))
    }

    static func signed(_ value: Double, _ digits: Int = 1) -> String {
        (value >= 0 ? "+" : "−") + number(abs(value), digits)
    }

    static func signedInteger(_ value: Int) -> String {
        value == 0 ? "0" : (value > 0 ? "+\(value)" : "−\(-value)")
    }

    static func date(_ date: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(.dateTime.hour().minute())
        if calendar.isDateInToday(date) { return String(localized: "today, \(time)") }
        if calendar.isDateInYesterday(date) { return String(localized: "yesterday, \(time)") }
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate("dMMMM")
        return formatter.string(from: date)
    }

    static func meta(_ project: PanoProject) -> String {
        String(localized: "\(String.frameCount(project.includedCount)) · \(Int(project.sweepDegrees))° · \(number(project.megapixels)) MP")
    }
}
