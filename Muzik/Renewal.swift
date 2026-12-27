import Foundation

/// When this copy of Muzik stops opening. Apps installed with Sideloadly carry the date with them:
/// 7 days with a free Apple account, about a year with a paid one.
enum Renewal {
    static let key = "renewalReminders"

    /// Nil if the app has no such date, as in the simulator.
    static let expiry: Date? = {
        guard let file = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: file) else { return nil }
        return date(in: data)
    }()

    /// The file is signed, with a readable list in the middle.
    static func date(in data: Data) -> Date? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let list = Data(data[start.lowerBound..<end.upperBound])
        let values = (try? PropertyListSerialization.propertyList(from: list, options: [], format: nil)) as? [String: Any]
        return values?["ExpirationDate"] as? Date
    }

    /// Six in the evening, two days and one day before. A week before too, if it lasts that long.
    static func reminders(for expiry: Date, now: Date, calendar: Calendar = .current) -> [Date] {
        [7, 2, 1].compactMap { days -> Date? in
            guard let day = calendar.date(byAdding: .day, value: -days, to: expiry),
                  let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: day),
                  evening > now, evening < expiry else { return nil }
            // On a 7-day install, "a week before" is the day it was installed.
            if days == 7, evening.timeIntervalSince(now) < 2 * 86_400 { return nil }
            return evening
        }
    }

    static func isSoon(_ expiry: Date, now: Date) -> Bool { expiry.timeIntervalSince(now) < 2 * 86_400 }
}
