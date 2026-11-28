import Foundation
import Testing
@testable import Inkling

/// 添え書きの時刻（要件 D-4）。
struct NoteTimeTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        calendar.locale = Locale(identifier: "ja_JP")
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    @Test func 同じ日は時刻だけ() {
        #expect(NoteTime.string(for: date(29, 8, 5), relativeTo: date(29, 10, 0), calendar: calendar) == "8:05")
    }

    @Test func 前の日は昨日と時刻() {
        #expect(NoteTime.string(for: date(28, 23, 5), relativeTo: date(29, 0, 10), calendar: calendar) == "昨日 23:05")
    }

    @Test func それより前は月日() {
        #expect(NoteTime.string(for: date(27, 12, 0), relativeTo: date(29, 10, 0), calendar: calendar) == "11月27日")
    }

    @Test func 渡した暦のタイムゾーンで時刻を書く() {
        // 日本時間の 0:30 は、UTC では前の日の 15:30。暦が日本時間なら、どの端末でも「0:30」になる。
        #expect(NoteTime.string(for: date(29, 0, 30), relativeTo: date(29, 9, 0), calendar: calendar) == "0:30")
    }

    @Test func 次の日付の変わり目() {
        #expect(NoteTime.nextMidnight(after: date(29, 23, 59), calendar: calendar) == date(30, 0, 0))
    }
}
