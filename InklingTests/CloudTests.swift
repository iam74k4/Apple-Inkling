import CloudKit
import Foundation
import PencilKit
import Testing
@testable import Inkling

/// iCloud の共有ゾーン（要件 T-2・T-3・T-25・T-33・T-34）。サーバーには触らず、記録への出し入れだけを確かめる。
struct CloudGroupTests {
    @Test func ゾーンの名前からグループに戻せる() throws {
        let id = UUID()
        let zoneID = CKRecordZone.ID(zoneName: CloudGroup.zoneName(kind: .couple, id: id), ownerName: "_owner")
        let group = try #require(CloudGroup(zoneID: zoneID))
        #expect(group.id == id)
        #expect(group.kind == .couple)
        #expect(group.ownerName == "_owner")
        #expect(!group.isOwner)
        #expect(group.zoneID == zoneID)
    }

    @Test func Inklingのゾーンでなければ読まない() {
        #expect(CloudGroup.parse(zoneName: "com.apple.coredata.cloudkit.zone") == nil)
        #expect(CloudGroup.parse(zoneName: "couple.not-a-uuid") == nil)
        // ひとり使いは iCloud に置かない。
        #expect(CloudGroup.parse(zoneName: "solo.\(UUID().uuidString)") == nil)
    }

    @Test func 相手は自分でないメンバー() {
        var group = CloudGroup(id: UUID(), kind: .couple, ownerName: CKCurrentUserDefaultName, createdAt: .now)
        group.upsert(.init(id: "me", name: "たかし", updatedAt: Date(timeIntervalSince1970: 10)))
        group.upsert(.init(id: "you", name: "あおい", widgetSizes: ["medium": WidgetSizeRecord(width: 336, height: 142)], updatedAt: Date(timeIntervalSince1970: 10)))
        #expect(group.isOwner)
        #expect(group.partner(me: "me")?.name == "あおい")
        #expect(group.doodleGroup(me: "me").name == "あおい")
        #expect(group.partnerWidgetSizes(me: "me")[.medium]?.width == 336)
        // ロック画面の寸法も受け取り、知らない置き場所（新しい版で足したもの）は飛ばす。
        group.upsert(.init(id: "you", name: "あおい", widgetSizes: ["lockScreen": WidgetSizeRecord(width: 156, height: 68), "watch": WidgetSizeRecord(width: 1, height: 1)], updatedAt: Date(timeIntervalSince1970: 20)))
        #expect(group.partnerWidgetSizes(me: "me") == [.lockScreen: WidgetSizeRecord(width: 156, height: 68)])
        // 同じ人の古い記録が後から届いても、新しい名前を残す。
        group.upsert(.init(id: "you", name: "あお", updatedAt: Date(timeIntervalSince1970: 5)))
        #expect(group.partner(me: "me")?.name == "あおい")
        // 自分が誰かまだ分からないときは、自分の Device を相手と取り違えないように、相手なしにする。
        #expect(group.partner(me: nil) == nil)
        #expect(group.doodleGroup(me: nil).name == "相手")
        #expect(group.partnerWidgetSizes(me: nil).isEmpty)
    }

    @Test func 読めないグループがあっても残りは読める() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "groups-\(UUID().uuidString).json")
        let store = GroupStore(url: url)
        let good = CloudGroup(id: UUID(), kind: .couple, ownerName: "_owner", createdAt: Date(timeIntervalSince1970: 100))
        try store.save([good])
        var json = try #require(String(data: Data(contentsOf: url), encoding: .utf8))
        json = json.replacingOccurrences(of: "[", with: "[{\"broken\":true},", options: [], range: json.range(of: "["))
        try Data(json.utf8).write(to: url)
        #expect(store.load().map(\.id) == [good.id])
    }
}

struct CloudRecordTests {
    private let zoneID = CKRecordZone.ID(zoneName: CloudGroup.zoneName(kind: .couple, id: UUID()), ownerName: "_owner")

    private func doodle(groupID: UUID) -> StoredDoodle {
        var drawing = PKDrawing()
        let points = [PKStrokePoint(location: CGPoint(x: 10, y: 10), timeOffset: 0, size: CGSize(width: 6, height: 6), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2),
                      PKStrokePoint(location: CGPoint(x: 90, y: 40), timeOffset: 0.2, size: CGSize(width: 6, height: 6), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)]
        drawing.strokes.append(PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: .now)))
        let text = TextItem(text: "おやすみ", centerX: 80, centerY: 60, size: .large, color: .ai, createdAt: Date(timeIntervalSince1970: 1_000))
        return StoredDoodle(
            drawing: drawing,
            meta: DoodleMeta(id: UUID(), from: "あおい", fromID: "_you", sentAt: Date(timeIntervalSince1970: 2_000), shape: .medium,
                             canvasWidth: 336, canvasHeight: 142, texts: [text], groupID: groupID)
        )
    }

    @Test func 一枚を記録に入れて戻せる() throws {
        let groupID = UUID()
        let original = doodle(groupID: groupID)
        let record = CKRecord(recordType: CloudRecords.doodleType, recordID: CloudRecords.doodleRecordID(original.id, in: zoneID))
        CloudRecords.fill(record, with: original)
        let restored = try #require(CloudRecords.doodle(from: record, groupID: groupID))
        #expect(restored.id == original.id)
        #expect(restored.meta.from == "あおい")
        #expect(restored.meta.fromID == "_you")
        #expect(restored.meta.shape == .medium)
        #expect(restored.meta.canvasSize == original.meta.canvasSize)
        #expect(restored.meta.texts.map(\.text) == ["おやすみ"])
        #expect(restored.meta.texts.first?.size == .large)
        #expect(restored.meta.groupID == groupID)
        #expect(restored.drawing.strokes.count == 1)
        // まだ保存していない記録は、端末の時刻で並べる（保存後は CloudKit の作成日時。要件 T-25）。
        #expect(restored.meta.sentAt == original.meta.sentAt)
    }

    @Test func 知らない紙の形や色は既定の値で読む() throws {
        let groupID = UUID()
        let original = doodle(groupID: groupID)
        let record = CKRecord(recordType: CloudRecords.doodleType, recordID: CloudRecords.doodleRecordID(original.id, in: zoneID))
        CloudRecords.fill(record, with: original)
        record[CloudRecords.DoodleField.shape] = "hexagon"
        record[CloudRecords.DoodleField.texts] = #"[{"broken":1},{"id":"\#(UUID().uuidString)","text":"またね","centerX":1,"centerY":2,"size":"huge","color":"gold","createdAt":"2026-11-29T00:00:00Z"}]"#
        let restored = try #require(CloudRecords.doodle(from: record, groupID: groupID))
        #expect(restored.meta.shape == .small)
        #expect(restored.meta.texts.map(\.text) == ["またね"])
        #expect(restored.meta.texts.first?.size == .medium)
        #expect(restored.meta.texts.first?.color == .sumi)
    }

    @Test func 送り主の欄が無い記録は作った人で見分ける() throws {
        var original = doodle(groupID: UUID())
        original.meta.fromID = nil
        let record = CKRecord(recordType: CloudRecords.doodleType, recordID: CloudRecords.doodleRecordID(original.id, in: zoneID))
        CloudRecords.fill(record, with: original)
        // まだ保存していない記録には作った人も無いので、送り主は分からないまま（自分の絵として読む）。
        let restored = try #require(CloudRecords.doodle(from: record, groupID: UUID(), me: "me"))
        #expect(restored.meta.fromID == nil)
        #expect(restored.meta.isMine(me: "me"))
    }

    @Test func 線のデータが無い記録は読まない() {
        let record = CKRecord(recordType: CloudRecords.doodleType, recordID: CKRecord.ID(recordName: UUID().uuidString, zoneID: zoneID))
        #expect(CloudRecords.doodle(from: record, groupID: UUID()) == nil)
    }

    @Test func 端末の記録から名前と寸法を読む() throws {
        let deviceID = UUID()
        let recordID = CloudRecords.deviceRecordID(deviceID, in: zoneID)
        #expect(CloudRecords.isDevice(recordID))
        #expect(CloudRecords.doodleID(of: recordID) == nil)
        let record = CKRecord(recordType: CloudRecords.deviceType, recordID: recordID)
        CloudRecords.fill(record, with: .init(memberID: "_me", name: "たかし", widgetSizes: ["large": WidgetSizeRecord(width: 336, height: 354)], updatedAt: Date(timeIntervalSince1970: 50)))
        let member = try #require(CloudRecords.member(from: record))
        #expect(member.id == "_me")
        #expect(member.name == "たかし")
        #expect(member.widgetSizes["large"]?.height == 354)
        #expect(member.updatedAt == Date(timeIntervalSince1970: 50))
    }

    @Test func 版の印を残して同じ記録に戻せる() throws {
        let record = CKRecord(recordType: CloudRecords.deviceType, recordID: CloudRecords.deviceRecordID(UUID(), in: zoneID))
        let data = CloudRecords.systemFields(of: record)
        let restored = try #require(CloudRecords.record(fromSystemFields: data))
        #expect(restored.recordID == record.recordID)
        #expect(restored.recordType == CloudRecords.deviceType)
    }
}

/// ウィジェットに出す一枚（要件 F-3・F-13）。
struct WidgetFeedTests {
    private func doodle(group: UUID?, fromID: String?, at seconds: TimeInterval) -> StoredDoodle {
        StoredDoodle(drawing: PKDrawing(), meta: DoodleMeta(id: UUID(), from: "x", fromID: fromID, sentAt: Date(timeIntervalSince1970: seconds),
                                                            shape: .small, canvasWidth: 100, canvasHeight: 100, groupID: group))
    }

    private func couple(paired: Bool) -> CloudGroup {
        var group = CloudGroup(id: UUID(), kind: .couple, ownerName: CKCurrentUserDefaultName, createdAt: .now)
        group.pairedAt = paired ? .now : nil
        return group
    }

    @Test func 相手がいれば相手の最新の一枚() {
        let group = couple(paired: true)
        let older = doodle(group: group.id, fromID: "you", at: 100)
        let newer = doodle(group: group.id, fromID: "you", at: 200)
        let mine = doodle(group: group.id, fromID: "me", at: 300)
        let solo = doodle(group: DoodleGroup.solo.id, fromID: nil, at: 400)
        #expect(WidgetFeed.pick(from: [older, mine, newer, solo], groups: [group], me: "me")?.id == newer.id)
    }

    @Test func 相手がまだ送っていなければ空() {
        let group = couple(paired: true)
        let mine = doodle(group: group.id, fromID: "me", at: 300)
        let solo = doodle(group: DoodleGroup.solo.id, fromID: nil, at: 400)
        #expect(WidgetFeed.pick(from: [mine, solo], groups: [group], me: "me") == nil)
    }

    @Test func 相手がいなければひとり使いの一枚() {
        let waiting = couple(paired: false)
        let old = doodle(group: nil, fromID: nil, at: 100)
        let solo = doodle(group: DoodleGroup.solo.id, fromID: nil, at: 200)
        #expect(WidgetFeed.pick(from: [old, solo], groups: [waiting], me: "me")?.id == solo.id)
    }

    @Test func 送り主のIDが無い一枚は自分の一枚() {
        #expect(doodle(group: nil, fromID: nil, at: 0).meta.isMine(me: "me"))
        #expect(doodle(group: nil, fromID: "me", at: 0).meta.isMine(me: "me"))
        #expect(!doodle(group: nil, fromID: "you", at: 0).meta.isMine(me: "me"))
    }
}
