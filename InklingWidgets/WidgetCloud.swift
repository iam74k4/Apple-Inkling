import CloudKit
import Foundation

/// ウィジェットから iCloud に直に読み書きする（要件 T-13・T-26・T-38）。
/// 同期の控え（CKSyncEngine）は開かず、記録1つだけを扱う。
enum WidgetCloud {
    private static var container: CKContainer? {
        guard let identifier = Bundle.main.object(forInfoDictionaryKey: "InklingCloudContainer") as? String,
              identifier.hasPrefix("iCloud.")
        else { return nil }
        return CKContainer(identifier: identifier)
    }

    /// 返事の記録1つを書く・消す。送れたら true。送れなければ、アプリが次に動いたときに送る。
    static func send(_ reaction: StoredReaction, adding: Bool, zone: CloudContext.Zone) async -> Bool {
        guard let container else { return false }
        let database = zone.database(in: container)
        let recordID = ReactionRecord.recordID(reaction, in: zone.zoneID)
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

    /// 時刻が来た一枚が、まだ iCloud にあるか（送った人が取り消していないか。要件 F-21・T-38）。
    /// 線の中身は取らず、記録があるかだけを見る。
    static func presence(of doodle: StoredDoodle, context: CloudContext?) async -> DoodlePresence {
        guard let context else { return .unknown }
        // つながっているグループに無い一枚は、解除されて消えたもの。
        guard let zone = context.zone(for: doodle.meta.groupID) else { return .gone }
        guard let container else { return .unknown }
        let recordID = DoodleRecordID.make(doodle.id, in: zone.zoneID)
        do {
            let results = try await zone.database(in: container).records(for: [recordID], desiredKeys: [])
            switch results[recordID] {
            case .success?: return .present
            case .failure(let error)?: return isGone(error) ? .gone : .unknown
            case nil: return .unknown
            }
        } catch {
            return isGone(error) ? .gone : .unknown
        }
    }

    private static func isGone(_ error: Error) -> Bool {
        guard let error = error as? CKError else { return false }
        return error.code == .unknownItem || error.code == .zoneNotFound || error.code == .userDeletedZone
    }
}
