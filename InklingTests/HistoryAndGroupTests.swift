import Foundation
import PencilKit
import Testing
@testable import Inkling

/// 綴り（要件 F-7・F-8）とグループ（要件 G-1・G-2）。
struct HistoryStoreTests {
    private func makeStore() -> HistoryStore {
        HistoryStore(directory: FileManager.default.temporaryDirectory.appending(path: "history-\(UUID().uuidString)"))
    }

    private func doodle(at seconds: TimeInterval, text: String = "またね") -> StoredDoodle {
        let item = TextItem(text: text, centerX: 50, centerY: 20, size: .medium, color: .shu, createdAt: Date(timeIntervalSince1970: seconds))
        return StoredDoodle(
            drawing: PKDrawing(),
            meta: DoodleMeta(id: UUID(), from: "自分", sentAt: Date(timeIntervalSince1970: seconds), shape: .medium,
                             canvasWidth: 336, canvasHeight: 128, texts: [item], groupID: DoodleGroup.solo.id)
        )
    }

    @Test func 新しい順に並ぶ() throws {
        let store = makeStore()
        let old = doodle(at: 100), new = doodle(at: 200), middle = doodle(at: 150)
        try store.add(old)
        try store.add(new)
        try store.add(middle)
        #expect(store.all().map(\.id) == [new.id, middle.id, old.id])
    }

    @Test func 取り消すと綴りから消える() throws {
        let store = makeStore()
        let first = doodle(at: 100), second = doodle(at: 200)
        try store.add(first)
        try store.add(second)
        try store.remove(second.id)
        #expect(store.all().map(\.id) == [first.id])
        // 無い一枚を取り消しても失敗しない。
        try store.remove(UUID())
    }

    @Test func 中身とグループがそのまま戻る() throws {
        let store = makeStore()
        let original = doodle(at: 300, text: "おつかれ")
        try store.add(original)
        let loaded = try #require(store.all().first)
        #expect(loaded.meta == original.meta)
        #expect(loaded.meta.groupID == DoodleGroup.solo.id)
    }

    @Test func 綴りにあるかを中身を読まずに確かめる() throws {
        let store = makeStore()
        let kept = doodle(at: 100)
        try store.add(kept)
        #expect(store.contains(kept.id))
        #expect(!store.contains(UUID()))
    }

    /// 時刻を決めて送った自分の一枚は、届く時刻に「届く時刻」の印を外すため、その時刻に並べ直す（要件 F-21）。
    @MainActor
    @Test func 自分の朝の手紙の届く時刻にも並べ直す() throws {
        let store = makeStore()
        // 保存すると秒より細かい所は丸まるので、きりのよい時刻で試す。
        let now = Date(timeIntervalSince1970: 1_000_000)
        let mine = StoredDoodle(
            drawing: PKDrawing(),
            meta: DoodleMeta(id: UUID(), from: "自分", fromID: "me", sentAt: now.addingTimeInterval(-60), shape: .medium,
                             canvasWidth: 336, canvasHeight: 128, groupID: DoodleGroup.solo.id, deliverAt: now.addingTimeInterval(600))
        )
        try store.add(mine)
        let model = HistoryModel(store: store)
        model.me = "me"
        model.reload(now: now)
        #expect(model.items.map(\.id) == [mine.id])
        #expect(model.nextArrival == mine.meta.deliverAt)
        model.reload(now: now.addingTimeInterval(601))
        #expect(model.nextArrival == nil)
        #expect(model.listedAt == now.addingTimeInterval(601))
    }

    @Test func 壊れたファイルがあっても残りは読める() throws {
        let store = makeStore()
        let good = doodle(at: 100)
        try store.add(good)
        try Data("こわれた".utf8).write(to: store.directory.appending(path: "broken.json"))
        #expect(store.all().map(\.id) == [good.id])
    }
}

struct GroupTests {
    @Test func 種類ごとの人数の上限() {
        #expect(GroupKind.solo.maxMembers == 1)
        #expect(GroupKind.couple.maxMembers == 2)
        #expect(GroupKind.friends.maxMembers == 8)
        #expect(GroupKind.family.maxMembers == 8)
    }

    @Test func 知らない種類は2人のグループとして読む() throws {
        let decoded = try JSONDecoder().decode(DoodleGroup.self, from: Data("""
        {"id":"00000000-0000-0000-0000-000000000002","name":"サークル","kind":"club"}
        """.utf8))
        #expect(decoded.kind == .couple)
        #expect(decoded.name == "サークル")
    }
}
