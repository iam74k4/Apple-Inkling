import AppIntents
import CloudKit
import WidgetKit

/// ウィジェットの ♡ ボタン（要件 F-5・T-13）。押すと、出ている相手の一枚に ♡ を付ける（もう付けていれば外す）。
/// ウィジェットは別のプロセスで動き、アプリの同期の控えは開かない（要件 T-26）。
/// 返事の記録1つを iCloud に直に書き、操作は App Group に置く（アプリが次に動いたときに写しへ入れる。送れなかった分はアプリが送る）。
struct HeartIntent: AppIntent {
    static let title: LocalizedStringResource = "♡ を送る"
    static let isDiscoverable = false

    @Parameter(title: "絵")
    var doodleID: String

    init() {}

    init(doodleID: UUID) {
        self.doodleID = doodleID.uuidString
    }

    func perform() async throws -> some IntentResult {
        let now = Date.now
        guard let id = UUID(uuidString: doodleID),
              let doodle = SharedStore.doodle(at: now), doodle.id == id,
              let groupID = doodle.meta.groupID,
              let context = SharedStore.loadCloudContext(), let me = context.me,
              let zone = context.zones.first(where: { $0.groupID == groupID }),
              !doodle.meta.isMine(me: me),
              let store = ReactionStore.standard
        else { return .result() }
        let reaction = StoredReaction(doodleID: id, kind: .heart, fromID: me, groupID: groupID, createdAt: now)
        let adding = !store.isOn(reaction)
        let sent = await WidgetCloud.send(reaction, adding: adding, zone: zone)
        ReactionOutbox.put(ReactionChange(reaction: reaction, added: adding, at: now, sent: sent))
        return .result()
    }
}

/// ウィジェットから iCloud に返事の記録1つを書く。
enum WidgetCloud {
    /// 送れたら true。送れなければ、アプリが次に動いたときに送る。
    static func send(_ reaction: StoredReaction, adding: Bool, zone: CloudContext.Zone) async -> Bool {
        guard let identifier = Bundle.main.object(forInfoDictionaryKey: "InklingCloudContainer") as? String,
              identifier.hasPrefix("iCloud.")
        else { return false }
        let container = CKContainer(identifier: identifier)
        let zoneID = CKRecordZone.ID(zoneName: zone.zoneName, ownerName: zone.ownerName)
        // 自分が作ったゾーンは自分のデータベース、招かれたゾーンは共有のデータベースにある。
        let database = zone.ownerName == CKCurrentUserDefaultName ? container.privateCloudDatabase : container.sharedCloudDatabase
        let recordID = ReactionRecord.recordID(reaction, in: zoneID)
        do {
            if adding {
                let record = CKRecord(recordType: ReactionRecord.type, recordID: recordID)
                ReactionRecord.fill(record, with: reaction)
                // 同じ名前の記録がもうあっても、そのまま上書きする（中身は同じ）。
                let result = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
                if case .failure(let error)? = result.saveResults[recordID] { throw error }
            } else {
                let result = try await database.modifyRecords(saving: [], deleting: [recordID])
                if case .failure(let error)? = result.deleteResults[recordID], (error as? CKError)?.code != .unknownItem { throw error }
            }
            return true
        } catch {
            return false
        }
    }
}
