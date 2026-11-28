import Foundation

/// 添え書きの時刻（要件 D-4）。「23:05」「昨日 23:05」「11月27日」の形にする。
/// 「39 秒前」のような書き方は、ウィジェットでは描いた時点のまま止まってしまうので使わない。
enum NoteTime {
    static func string(for date: Date, relativeTo now: Date, calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) {
            return time
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨日 \(time)"
        }
        return date.formatted(.dateTime.month().day())
    }

    /// now の次の日付の変わり目。ウィジェットはこの時刻にも描き直す（「昨日」に変えるため）。
    static func nextMidnight(after now: Date, calendar: Calendar = .current) -> Date {
        calendar.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime)
            ?? now.addingTimeInterval(24 * 60 * 60)
    }
}
