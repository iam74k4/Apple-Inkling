import CloudKit
import Foundation
import PencilKit
import Testing
@testable import Inkling

/// 送れなかったときの扱い（要件 R-5・T-4・T-21）。
struct SendFailureTests {
    @Test func つながらない失敗はあとで送り直す() {
        for code in [CKError.Code.networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .requestRateLimited] {
            #expect(SendFailure.classify(code) == .retryLater)
        }
    }

    @Test func 送り直しても届かない失敗は理由を出す() {
        #expect(SendFailure.classify(.limitExceeded) == .failed("絵が大きすぎて送れませんでした。"))
        #expect(SendFailure.classify(.quotaExceeded) == .failed("招待した人の iCloud の空きが足りないため、送れませんでした。"))
        #expect(SendFailure.classify(.invalidArguments) == .failed("送れなかった絵があります。"))
    }

    @Test func 版の食い違いと記録やゾーンが無いときを見分ける() {
        #expect(SendFailure.classify(.serverRecordChanged) == .conflict)
        #expect(SendFailure.classify(.unknownItem) == .unknownItem)
        #expect(SendFailure.classify(.zoneNotFound) == .zoneGone)
        #expect(SendFailure.classify(.userDeletedZone) == .zoneGone)
    }

    @Test func 自分のゾーンが消えても相手の解除とは言わない() {
        #expect(SendFailure.zoneGoneNotice(isOwner: true) == nil)
        #expect(SendFailure.zoneGoneNotice(isOwner: false) == "相手が解除しました。")
    }

    @Test func 線のデータは200KBまで() {
        #expect(DoodleLimits.fits(drawingBytes: 200 * 1024))
        #expect(!DoodleLimits.fits(drawingBytes: 200 * 1024 + 1))
    }

    @Test func 送れなかった一枚の印を付けて外せる() {
        let store = FailedSends(url: FileManager.default.temporaryDirectory.appending(path: "failed-\(UUID().uuidString).json"))
        let a = UUID(), b = UUID()
        store.insert(a)
        store.insert(b)
        store.insert(a)
        #expect(store.all() == [a, b])
        store.remove(a)
        #expect(store.all() == [b])
    }
}

/// 送り主の名前（相手の画面に「自分」と出さない）。
struct SenderNameTests {
    @Test func 打った名前を前後の空白を除いて使う() {
        #expect(AppModel.senderName(typed: "  あおい ", known: "前の名前") == "あおい")
    }

    @Test func 空なら前に相手へ渡した名前を使う() {
        #expect(AppModel.senderName(typed: "  ", known: "あおい") == "あおい")
        #expect(AppModel.senderName(typed: "", known: nil) == "")
    }

    @Test func 名前が空で届いた一枚は相手と出す() throws {
        let zone = CKRecordZone.ID(zoneName: "couple.\(UUID().uuidString)", ownerName: CKCurrentUserDefaultName)
        let doodle = StoredDoodle(drawing: PKDrawing(), meta: DoodleMeta(id: UUID(), from: "", fromID: "you", sentAt: .now,
                                                                         shape: .small, canvasWidth: 100, canvasHeight: 100))
        let record = CKRecord(recordType: CloudRecords.doodleType, recordID: CloudRecords.doodleRecordID(doodle.id, in: zone))
        CloudRecords.fill(record, with: doodle)
        #expect(try #require(CloudRecords.doodle(from: record, groupID: UUID())).meta.from == "相手")
    }
}

/// まだ開いていない相手の一枚（要件 F-7）。
struct SeenDoodlesTests {
    private func defaults() -> UserDefaults {
        let name = "seen-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func doodle(fromID: String?, at seconds: TimeInterval) -> StoredDoodle {
        StoredDoodle(drawing: PKDrawing(), meta: DoodleMeta(id: UUID(), from: "x", fromID: fromID, sentAt: Date(timeIntervalSince1970: seconds),
                                                            shape: .small, canvasWidth: 100, canvasHeight: 100, groupID: UUID()))
    }

    @Test func 開くまで相手の一枚は新しい() {
        let seen = SeenDoodles(defaults: defaults(), now: Date(timeIntervalSince1970: 100))
        let partner = doodle(fromID: "you", at: 200)
        #expect(seen.isNew(partner, me: "me"))
        seen.markSeen(partner.id)
        #expect(!seen.isNew(partner, me: "me"))
    }

    @Test func 自分の一枚と前から届いていた一枚は新しくない() {
        let seen = SeenDoodles(defaults: defaults(), now: Date(timeIntervalSince1970: 100))
        #expect(!seen.isNew(doodle(fromID: "me", at: 200), me: "me"))
        #expect(!seen.isNew(doodle(fromID: nil, at: 200), me: "me"))
        #expect(!seen.isNew(doodle(fromID: "you", at: 50), me: "me"))
    }
}

/// 綴りの読み込みの作り置き（書き換わったファイルだけを読み直す）。
struct HistoryCacheTests {
    private func doodle(at seconds: TimeInterval) -> StoredDoodle {
        StoredDoodle(drawing: PKDrawing(), meta: DoodleMeta(id: UUID(), from: "自分", sentAt: Date(timeIntervalSince1970: seconds),
                                                            shape: .small, canvasWidth: 100, canvasHeight: 100, groupID: DoodleGroup.solo.id))
    }

    @Test func 足した一枚と消した一枚と書き換えた一枚を読み直す() throws {
        let store = HistoryStore(directory: FileManager.default.temporaryDirectory.appending(path: "cache-\(UUID().uuidString)"))
        var cache = HistoryCache()
        let a = doodle(at: 100), b = doodle(at: 200)
        try store.add(a)
        #expect(cache.doodles(in: store).map(\.id) == [a.id])
        try store.add(b)
        #expect(cache.doodles(in: store).map(\.id) == [b.id, a.id])
        try store.remove(a.id)
        #expect(cache.doodles(in: store).map(\.id) == [b.id])
        var changed = b
        changed.meta.sentAt = Date(timeIntervalSince1970: 300)
        // 日時の変わり目が同じにならないように、少し待ってから書き換える。
        Thread.sleep(forTimeInterval: 0.01)
        try store.add(changed)
        #expect(cache.doodles(in: store).first?.meta.sentAt == changed.meta.sentAt)
    }
}

/// ウィジェットから開く一枚（要件 F-20）と、VoiceOver・共有の呼び名。
/// CanvasScreen の関数は MainActor にあるので、テストも MainActor で動かす（Swift 6 の並行性の警告を出さない）。
@MainActor
struct OpenURLAndTitleTests {
    @Test func ウィジェットのURLからその一枚を開く() throws {
        let store = HistoryStore(directory: FileManager.default.temporaryDirectory.appending(path: "open-\(UUID().uuidString)"))
        let doodle = StoredDoodle(drawing: PKDrawing(), meta: DoodleMeta(id: UUID(), from: "あおい", fromID: "you", sentAt: .now,
                                                                         shape: .small, canvasWidth: 100, canvasHeight: 100))
        try store.add(doodle)
        let url = try #require(URL(string: "inkling://doodle/\(doodle.id.uuidString)"))
        #expect(CanvasScreen.doodle(for: url, store: store)?.id == doodle.id)
        #expect(CanvasScreen.doodle(for: try #require(URL(string: "https://example.com/doodle/\(doodle.id.uuidString)")), store: store) == nil)
    }

    @Test func 自分の一枚は自分の絵と呼ぶ() {
        let meta = DoodleMeta(id: UUID(), from: "自分", sentAt: .now, shape: .small, canvasWidth: 100, canvasHeight: 100)
        #expect(meta.title(mine: true) == "自分の絵")
        #expect(meta.accessibilityText(relativeTo: .now, mine: true).hasPrefix("自分の絵、"))
        #expect(meta.title(mine: false) == "自分 からの絵")
    }

    @Test func 相手の時刻で書き添える() throws {
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        // 2026-12-01 22:00 UTC は、東京の 12月2日 7:00。
        let date = Date(timeIntervalSince1970: 1_796_162_400)
        let now = date.addingTimeInterval(-3_600)
        let text = DeliveryTimeSheet.partnerTime(date, in: tokyo, now: now)
        #expect(text.hasPrefix("相手の時刻で "))
        // 端末の言語で書き方が変わる（7:00・7:00 AM）ので、相手の土地の「7時」であることだけを見る。
        #expect(text.contains("7:00"))
    }
}

/// 紙を白に戻す（「ひとつ戻す」で戻せる）。
@MainActor
struct ClearPaperTests {
    @Test func 白に戻してもひとつ戻すで戻る() {
        DraftStore.clear()
        let model = CanvasModel()
        model.commitText(TextItem(text: "またね", centerX: 50, centerY: 50, size: .medium, color: .sumi, createdAt: .now))
        #expect(model.hasContent)
        model.clearPaper()
        #expect(!model.hasContent)
        model.undo()
        #expect(model.texts.map(\.text) == ["またね"])
        DraftStore.clear()
    }
}

/// ロック画面の添え書き（要件 D-4）。絵の枠は、名前と時刻の1行の分だけ低くなる。
struct LockScreenFooterTests {
    @Test func ロック画面の絵の枠は添え書きの分だけ低い() {
        let content = WidgetLayout.contentSize(for: CGSize(width: 160, height: 72), accessory: true)
        #expect(content.width == 160 - WidgetLayout.accessoryInset * 2)
        #expect(content.height == 72 - WidgetLayout.accessoryInset * 2 - WidgetLayout.accessoryFooter)
        #expect(WidgetPlacement.lockScreen.outerSize(forContent: content) == CGSize(width: 160, height: 72))
    }
}
