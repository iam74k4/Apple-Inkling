import Foundation
import Testing
@testable import Inkling

/// 初めての人への案内を、いつ出していつ消すか（要件 F-22）。
struct FirstRunGuideTests {
    @Test func ウィジェットを置くまで案内を出す() {
        #expect(FirstRunGuide.pending(widgetPlaced: false, paired: false, seen: [.invite]) == [.widget])
        #expect(FirstRunGuide.pending(widgetPlaced: true, paired: false, seen: [.invite]) == [])
    }

    @Test func ウィジェットをまだ聞いていない間は出さない() {
        #expect(FirstRunGuide.pending(widgetPlaced: nil, paired: false, seen: [.invite]) == [])
    }

    @Test func ウィジェットの案内は読んだだけでは消えない() {
        #expect(FirstRunGuide.pending(widgetPlaced: false, paired: false, seen: [.widget, .invite]) == [.widget])
    }

    @Test func 招待の案内はつながるか一度開くまで() {
        #expect(FirstRunGuide.pending(widgetPlaced: true, paired: false, seen: []) == [.invite])
        #expect(FirstRunGuide.pending(widgetPlaced: true, paired: false, seen: [.invite]) == [])
        #expect(!FirstRunGuide.pending(widgetPlaced: true, paired: true, seen: []).contains(.invite))
    }

    @Test func 朝の手紙の案内はつながった後に一度だけ() {
        #expect(!FirstRunGuide.pending(widgetPlaced: true, paired: false, seen: []).contains(.morning))
        #expect(FirstRunGuide.pending(widgetPlaced: true, paired: true, seen: [.invite]) == [.morning])
        #expect(FirstRunGuide.pending(widgetPlaced: true, paired: true, seen: [.invite, .morning]) == [])
    }

    @Test func 多くても二つをウィジェットから順に出す() {
        #expect(FirstRunGuide.pending(widgetPlaced: false, paired: false, seen: []) == [.widget, .invite])
        #expect(FirstRunGuide.pending(widgetPlaced: false, paired: true, seen: []) == [.widget, .morning])
    }

    @Test func 済んだ案内を覚えておく() throws {
        let name = "guide-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(FirstRunGuide.loadSeen(from: defaults) == [])
        FirstRunGuide.saveSeen([.invite, .morning], to: defaults)
        #expect(FirstRunGuide.loadSeen(from: defaults) == [.invite, .morning])
    }
}
