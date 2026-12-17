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

    @Test func 朝に届ける時刻は相手の朝の時刻と土地で決める() {
        var group = CloudGroup(id: UUID(), kind: .couple, ownerName: CKCurrentUserDefaultName, createdAt: .now)
        group.upsert(.init(id: "you", name: "あおい", updatedAt: Date(timeIntervalSince1970: 10), morningMinutes: 6 * 60 + 30, timeZone: "Asia/Tokyo"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 22))!
        #expect(group.partnerMorning(me: "me", after: now) == calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 6, minute: 30)))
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

    @Test func 届ける時刻を記録に入れて戻せる() throws {
        var original = doodle(groupID: UUID())
        original.meta.deliverAt = Date(timeIntervalSince1970: 9_000)
        let record = CKRecord(recordType: CloudRecords.doodleType, recordID: CloudRecords.doodleRecordID(original.id, in: zoneID))
        CloudRecords.fill(record, with: original)
        let restored = try #require(CloudRecords.doodle(from: record, groupID: UUID()))
        #expect(restored.meta.deliverAt == Date(timeIntervalSince1970: 9_000))
        // すぐ送った一枚には、届ける時刻の欄を書かない。
        let now = doodle(groupID: UUID())
        let plain = CKRecord(recordType: CloudRecords.doodleType, recordID: CloudRecords.doodleRecordID(now.id, in: zoneID))
        CloudRecords.fill(plain, with: now)
        #expect(plain[CloudRecords.DoodleField.deliverAt] == nil)
    }

    @Test func 返事を記録に入れて戻せる() throws {
        let reaction = StoredReaction(doodleID: UUID(), kind: .thanks, fromID: "_you", groupID: UUID(), createdAt: Date(timeIntervalSince1970: 3_000))
        let recordID = ReactionRecord.recordID(reaction, in: zoneID)
        #expect(ReactionRecord.isReaction(recordID))
        #expect(!CloudRecords.isDevice(recordID))
        #expect(CloudRecords.doodleID(of: recordID) == nil)
        let record = CKRecord(recordType: ReactionRecord.type, recordID: recordID)
        ReactionRecord.fill(record, with: reaction)
        let restored = try #require(ReactionRecord.reaction(from: record, groupID: reaction.groupID))
        #expect(restored == reaction)
        // 同じ人・同じ一枚・同じスタンプなら、記録の名前は同じ（何度押しても1つ）。
        var again = reaction
        again.createdAt = .now
        #expect(again.id == reaction.id)
    }

    @Test func 知らないスタンプの返事は読まない() {
        let record = CKRecord(recordType: ReactionRecord.type, recordID: CKRecord.ID(recordName: "reaction.x", zoneID: zoneID))
        record[ReactionRecord.Field.doodleID] = UUID().uuidString
        record[ReactionRecord.Field.kind] = "wink"
        record[ReactionRecord.Field.fromID] = "_you"
        #expect(ReactionRecord.reaction(from: record, groupID: UUID()) == nil)
    }

    @Test func 通報には絵と描いた人と一枚のIDだけを入れる() throws {
        let original = doodle(groupID: UUID())
        let file = FileManager.default.temporaryDirectory.appending(path: "report-test-\(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let record = CloudRecords.report(of: original, imageFile: file)
        #expect(record.recordType == CloudRecords.reportType)
        #expect(Set(record.allKeys()) == [CloudRecords.ReportField.image, CloudRecords.ReportField.reportedID, CloudRecords.ReportField.doodleID, CloudRecords.ReportField.drawnAt])
        #expect(record[CloudRecords.ReportField.reportedID] as? String == "_you")
        #expect(record[CloudRecords.ReportField.doodleID] as? String == original.id.uuidString)
        // 名前は送らない（要件 T-28）。
        #expect(record.allKeys().allSatisfy { !($0.contains("name") || $0.contains("Name")) })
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
        CloudRecords.fill(record, with: .init(memberID: "_me", name: "たかし", widgetSizes: ["large": WidgetSizeRecord(width: 336, height: 354)], updatedAt: Date(timeIntervalSince1970: 50),
                                              morningMinutes: 6 * 60, timeZone: "Asia/Tokyo"))
        let member = try #require(CloudRecords.member(from: record))
        #expect(member.id == "_me")
        #expect(member.name == "たかし")
        #expect(member.widgetSizes["large"]?.height == 354)
        #expect(member.updatedAt == Date(timeIntervalSince1970: 50))
        #expect(member.morningMinutes == 360)
        #expect(member.timeZone == "Asia/Tokyo")
        // 前の版の端末の記録（朝の時刻が無い）や、変な値は、無いものとして読む。
        record[CloudRecords.DeviceField.morningMinutes] = 99_999
        record[CloudRecords.DeviceField.timeZone] = "Mars/Olympus"
        let odd = try #require(CloudRecords.member(from: record))
        #expect(odd.morningMinutes == nil)
        #expect(odd.timeZone == nil)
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
        let solo = doodle(group: DoodleGroup.solo.id, fromID: nil, at: 50)
        let older = doodle(group: group.id, fromID: "you", at: 100)
        let newer = doodle(group: group.id, fromID: "you", at: 200)
        let mine = doodle(group: group.id, fromID: "me", at: 300)
        #expect(WidgetFeed.pick(from: [older, mine, newer, solo], groups: [group], me: "me")?.id == newer.id)
    }

    @Test func ふたりでも自分へ送った新しい一枚を出す() {
        let group = couple(paired: true)
        let partner = doodle(group: group.id, fromID: "you", at: 200)
        let mine = doodle(group: group.id, fromID: "me", at: 300)
        let solo = doodle(group: DoodleGroup.solo.id, fromID: nil, at: 400)
        #expect(WidgetFeed.pick(from: [partner, mine, solo], groups: [group], me: "me")?.id == solo.id)
    }

    @Test func 相手からも自分へも無ければ空() {
        let group = couple(paired: true)
        let mine = doodle(group: group.id, fromID: "me", at: 300)
        #expect(WidgetFeed.pick(from: [mine], groups: [group], me: "me") == nil)
    }

    @Test func 相手がいなければひとり使いの一枚() {
        let waiting = couple(paired: false)
        let old = doodle(group: nil, fromID: nil, at: 100)
        let solo = doodle(group: DoodleGroup.solo.id, fromID: nil, at: 200)
        #expect(WidgetFeed.pick(from: [old, solo], groups: [waiting], me: "me")?.id == solo.id)
    }

    @Test func 時刻を決めた相手の一枚は時刻になるまで出さない() {
        let group = couple(paired: true)
        let earlier = doodle(group: group.id, fromID: "you", at: 100)
        var letter = doodle(group: group.id, fromID: "you", at: 200)
        letter.meta.deliverAt = Date(timeIntervalSince1970: 1_000)
        // 朝の手紙より後に、すぐ送った一枚。届いたのはこちらが先。
        let later = doodle(group: group.id, fromID: "you", at: 300)
        let doodles = [earlier, letter, later]
        #expect(WidgetFeed.pick(from: doodles, groups: [group], me: "me", now: Date(timeIntervalSince1970: 500))?.id == later.id)
        #expect(WidgetFeed.upcoming(from: doodles, groups: [group], me: "me", now: Date(timeIntervalSince1970: 500))?.id == letter.id)
        // 時刻が来たら、届いた順で一番新しい朝の手紙を出す。
        #expect(WidgetFeed.pick(from: doodles, groups: [group], me: "me", now: Date(timeIntervalSince1970: 1_000))?.id == letter.id)
        #expect(WidgetFeed.upcoming(from: doodles, groups: [group], me: "me", now: Date(timeIntervalSince1970: 1_000)) == nil)
    }

    @Test func 送り主のIDが無い一枚は自分の一枚() {
        #expect(doodle(group: nil, fromID: nil, at: 0).meta.isMine(me: "me"))
        #expect(doodle(group: nil, fromID: "me", at: 0).meta.isMine(me: "me"))
        #expect(!doodle(group: nil, fromID: "you", at: 0).meta.isMine(me: "me"))
    }
}

/// 返事の写し（要件 F-5・T-13・T-26）。ウィジェットの ♡ ボタンの操作を重ねて、いま付いているかを決める。
/// ウィジェットが出す一枚と、描き直す時刻（要件 F-21・T-38）。取り消された朝の手紙は出さない。
struct WidgetChoiceTests {
    private func doodle(deliverAt seconds: TimeInterval? = nil) -> StoredDoodle {
        StoredDoodle(drawing: PKDrawing(), meta: DoodleMeta(id: UUID(), from: "x", fromID: "you", sentAt: Date(timeIntervalSince1970: 100),
                                                            shape: .small, canvasWidth: 100, canvasHeight: 100, groupID: UUID(),
                                                            deliverAt: seconds.map(Date.init(timeIntervalSince1970:))))
    }

    @Test func 時刻が来た一枚はiCloudにあれば出す() {
        let latest = doodle(), letter = doodle(deliverAt: 1_000)
        let now = Date(timeIntervalSince1970: 1_001)
        #expect(WidgetChoice.needsCheck(letter, at: now))
        #expect(WidgetChoice.doodle(latest: latest, upcoming: letter, presence: .present, at: now)?.id == letter.id)
    }

    @Test func 取り消された一枚は出さない() {
        let latest = doodle(), letter = doodle(deliverAt: 1_000)
        #expect(WidgetChoice.doodle(latest: latest, upcoming: letter, presence: .gone, at: Date(timeIntervalSince1970: 1_001))?.id == latest.id)
    }

    @Test func 確かめられなければ出す() {
        let latest = doodle(), letter = doodle(deliverAt: 1_000)
        #expect(WidgetChoice.doodle(latest: latest, upcoming: letter, presence: .unknown, at: Date(timeIntervalSince1970: 1_001))?.id == letter.id)
    }

    @Test func 時刻の前の一枚は出さず確かめもしない() {
        let latest = doodle(), letter = doodle(deliverAt: 1_000)
        let now = Date(timeIntervalSince1970: 999)
        #expect(!WidgetChoice.needsCheck(letter, at: now))
        #expect(WidgetChoice.doodle(latest: latest, upcoming: letter, presence: .present, at: now)?.id == latest.id)
    }

    @Test func 届く時刻に描き直しを頼む() {
        let now = Date(timeIntervalSince1970: 1_000)
        // 1時間より先なら、1時間後。
        #expect(WidgetChoice.nextReload(after: now, upcoming: doodle(deliverAt: 10_000)) == now.addingTimeInterval(3_600))
        // 1時間より前なら、届く時刻。
        #expect(WidgetChoice.nextReload(after: now, upcoming: doodle(deliverAt: 1_600)) == Date(timeIntervalSince1970: 1_600))
        // 届く一枚が無い・もう過ぎていれば、1時間後。
        #expect(WidgetChoice.nextReload(after: now, upcoming: nil) == now.addingTimeInterval(3_600))
        #expect(WidgetChoice.nextReload(after: now, upcoming: doodle(deliverAt: 500)) == now.addingTimeInterval(3_600))
    }

    @Test func ゾーンの持ち主でデータベースと記録の名前が決まる() {
        let id = UUID()
        let mine = CloudContext.Zone(groupID: UUID(), zoneName: "z", ownerName: CKCurrentUserDefaultName)
        let recordID = DoodleRecordID.make(id, in: mine.zoneID)
        #expect(recordID == CloudRecords.doodleRecordID(id, in: mine.zoneID))
        #expect(recordID.recordName == id.uuidString)
        let context = CloudContext(me: "me", zones: [mine])
        #expect(context.zone(for: mine.groupID) == mine)
        #expect(context.zone(for: UUID()) == nil)
        #expect(context.zone(for: nil) == nil)
    }
}

/// ウィジェットの ♡ ボタンの操作を、アプリが写しと iCloud に入れる段取り（要件 T-13・T-26）。
struct ReactionPlanTests {
    private func change(added: Bool, sent: Bool) -> ReactionChange {
        ReactionChange(
            reaction: StoredReaction(doodleID: UUID(), kind: .heart, fromID: "me", groupID: UUID(), createdAt: .now),
            added: added, at: .now, sent: sent
        )
    }

    @Test func ウィジェットが送れた操作は写しにだけ入れる() {
        #expect(ReactionPlan.make(for: change(added: true, sent: true), doodleExists: true) == ReactionPlan(keep: true, send: nil))
        #expect(ReactionPlan.make(for: change(added: false, sent: true), doodleExists: true) == ReactionPlan(keep: false, send: nil))
    }

    @Test func 送れなかった操作はアプリが送る() {
        #expect(ReactionPlan.make(for: change(added: true, sent: false), doodleExists: true) == ReactionPlan(keep: true, send: true))
        #expect(ReactionPlan.make(for: change(added: false, sent: false), doodleExists: true) == ReactionPlan(keep: false, send: false))
    }

    @Test func 消えた一枚への_ハートは残さずiCloudからも消す() {
        #expect(ReactionPlan.make(for: change(added: true, sent: true), doodleExists: false) == ReactionPlan(keep: false, send: false))
        #expect(ReactionPlan.make(for: change(added: true, sent: false), doodleExists: false) == ReactionPlan(keep: false, send: false))
        #expect(ReactionPlan.make(for: change(added: false, sent: true), doodleExists: false) == ReactionPlan(keep: false, send: nil))
    }
}

struct ReactionStoreTests {
    private func store() -> ReactionStore {
        ReactionStore(url: FileManager.default.temporaryDirectory.appending(path: "reactions-\(UUID().uuidString).json"))
    }

    private func heart(_ doodleID: UUID = UUID()) -> StoredReaction {
        StoredReaction(doodleID: doodleID, kind: .heart, fromID: "me", groupID: UUID(), createdAt: Date(timeIntervalSince1970: 10))
    }

    @Test func 付けて外せる() {
        let store = store()
        let reaction = heart()
        store.add(reaction)
        store.add(reaction)
        #expect(store.all().count == 1)
        #expect(store.isOn(reaction, outbox: []))
        store.remove(id: reaction.id)
        #expect(store.all().isEmpty)
    }

    @Test func ウィジェットの操作は新しいほうが勝つ() {
        let store = store()
        let reaction = heart()
        store.add(reaction)
        let off = ReactionChange(reaction: reaction, added: false, at: Date(timeIntervalSince1970: 20), sent: true)
        let on = ReactionChange(reaction: reaction, added: true, at: Date(timeIntervalSince1970: 30), sent: false)
        #expect(!store.isOn(reaction, outbox: [off]))
        #expect(store.isOn(reaction, outbox: [off, on]))
        // ほかの一枚への操作は関係ない。
        #expect(store.isOn(reaction, outbox: [ReactionChange(reaction: heart(), added: false, at: .now, sent: true)]))
    }

    @Test func 一枚ごとにまとめて消せる() {
        let store = store()
        let doodleID = UUID()
        store.add(heart(doodleID))
        store.add(StoredReaction(doodleID: doodleID, kind: .laugh, fromID: "you", groupID: UUID(), createdAt: .now))
        let other = heart()
        store.add(other)
        store.removeAll { $0.doodleID == doodleID }
        #expect(store.all().map(\.id) == [other.id])
    }

    @Test func 読めない返事があっても残りは読める() throws {
        let store = store()
        let reaction = heart()
        store.add(reaction)
        var json = try #require(String(data: Data(contentsOf: store.url), encoding: .utf8))
        json = json.replacingOccurrences(of: "[", with: "[{\"kind\":\"wink\"},", options: [], range: json.range(of: "["))
        try Data(json.utf8).write(to: store.url)
        #expect(store.all().map(\.id) == [reaction.id])
    }
}

/// 問い合わせ先（要件 F-9）。
struct SupportLinksTests {
    @Test func 問い合わせはOpusHallのサポートのページ() {
        #expect(SupportLinks.support.host() == "opushall.dev")
        #expect(SupportLinks.support.path() == "/apps/item/inkling/support")
    }
}
