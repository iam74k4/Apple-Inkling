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

    @Test func これから届く時刻は今日_明日_月日の順に書く() {
        // 要件 F-21：送った側の並びに「7:00 に届く」と出す。
        #expect(NoteTime.upcoming(date(29, 23, 0), relativeTo: date(29, 22, 0), calendar: calendar) == "23:00")
        #expect(NoteTime.upcoming(date(30, 7, 0), relativeTo: date(29, 22, 0), calendar: calendar) == "明日 7:00")
        let december = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 7))!
        #expect(NoteTime.upcoming(december, relativeTo: date(29, 22, 0), calendar: calendar) == "12月2日 7:00")
    }

    @Test func 朝の時刻は届け先の土地で数える() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        // 日本時間 22:00 に送ると、次の朝 7:00（日本時間）に届く。
        #expect(NoteTime.nextMorning(after: date(29, 22, 0), minutes: 7 * 60, in: tokyo) == date(30, 7, 0))
        // 日付が変わった後の 5:00 なら、その日の 7:00。
        #expect(NoteTime.nextMorning(after: date(30, 5, 0), minutes: 7 * 60, in: tokyo) == date(30, 7, 0))
        // 届け先がロンドンなら、ロンドンの 7:00（冬は日本時間の 16:00）。
        let london = TimeZone(identifier: "Europe/London")!
        #expect(NoteTime.nextMorning(after: date(29, 22, 0), minutes: 7 * 60, in: london) == date(30, 16, 0))
        // 変な値は1日の中に収める。
        #expect(NoteTime.nextMorning(after: date(29, 22, 0), minutes: 99_999, in: tokyo) == date(29, 23, 59))
    }
}
