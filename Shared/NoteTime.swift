import Foundation

/// 添え書きの時刻（要件 D-4）。「23:05」「昨日 23:05」「11月27日」の形にする。
/// 「39 秒前」のような書き方は、ウィジェットでは描いた時点のまま止まってしまうので使わない。
enum NoteTime {
    static func string(for date: Date, relativeTo now: Date, calendar: Calendar = .current) -> String {
        // 日付の判定と文字にする時刻で、同じ暦とタイムゾーンを使う。
        var timeStyle = Date.FormatStyle(date: .omitted, time: .shortened)
        timeStyle.calendar = calendar
        timeStyle.timeZone = calendar.timeZone
        timeStyle.locale = calendar.locale ?? .autoupdatingCurrent
        let time = date.formatted(timeStyle)
        if calendar.isDate(date, inSameDayAs: now) {
            return time
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨日 \(time)"
        }
        var dayStyle = Date.FormatStyle(date: .omitted, time: .omitted).month().day()
        dayStyle.calendar = calendar
        dayStyle.timeZone = calendar.timeZone
        dayStyle.locale = calendar.locale ?? .autoupdatingCurrent
        return date.formatted(dayStyle)
    }

    /// now の次の日付の変わり目。ウィジェットはこの時刻にも描き直す（「昨日」に変えるため）。
    static func nextMidnight(after now: Date, calendar: Calendar = .current) -> Date {
        calendar.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime)
            ?? now.addingTimeInterval(24 * 60 * 60)
    }
}
