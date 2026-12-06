import CloudKit
import Foundation

/// ウィジェットが iCloud に直に読み書きするための手がかり（App Group の cloud-context.json。アプリが書く）。
/// ♡ のボタンが返事を書くのと（要件 F-5・T-13）、時刻が来た一枚が取り消されていないかを確かめるのに使う（要件 F-21・T-38）。
/// 通知サービス拡張も、届いた知らせの記録を取りに行くのと、通知の文に相手の名前を書くのに使う（要件 T-8・T-9）。
struct CloudContext: Codable, Sendable, Equatable {
    /// 自分の iCloud のユーザーの記録の名前。
    var me: String?
    /// 相手とつながっているグループのゾーン。
    var zones: [Zone]

    struct Zone: Codable, Sendable, Equatable {
        var groupID: UUID
        var zoneName: String
        /// ゾーンの持ち主。自分が作ったゾーンなら CKCurrentUserDefaultName（自分のデータベースにある）。
        var ownerName: String
        /// メンバーの iCloud のユーザーの記録の名前 → 名前。通知サービス拡張が、返事の通知に名前を書くのに使う。
        /// 前の版の写しには無い。
        var names: [String: String]? = nil

        var zoneID: CKRecordZone.ID {
            CKRecordZone.ID(zoneName: zoneName, ownerName: ownerName)
        }

        /// 自分が作ったゾーンは自分のデータベース、招かれたゾーンは共有のデータベースにある。
        func database(in container: CKContainer) -> CKDatabase {
            ownerName == CKCurrentUserDefaultName ? container.privateCloudDatabase : container.sharedCloudDatabase
        }
    }

    func zone(for groupID: UUID?) -> Zone? {
        guard let groupID else { return nil }
        return zones.first { $0.groupID == groupID }
    }
}

/// 一枚の記録の ID。投函する前に決めた一枚の ID そのもの（要件 R-5）。アプリとウィジェットで同じものを使う。
enum DoodleRecordID {
    static func make(_ id: UUID, in zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: id.uuidString, zoneID: zoneID)
    }
}

/// 時刻が来た一枚が、iCloud にまだあるか（送った人が取り消していないか。要件 F-21・T-38）。
enum DoodlePresence: Sendable, Equatable {
    case present
    /// 記録かゾーンが無い（取り消された・解除された）。
    case gone
    /// 確かめられなかった（つながっていない、など）。
    case unknown
}

/// ウィジェットに出す一枚と、次に描き直す時刻を決める（要件 F-3・F-21・T-38）。
enum WidgetChoice {
    /// 時刻が来た一枚は、取り消されたと分かったときは出さない。
    /// 確かめられなかったときは出す（アプリも、つながっていないときは手元の写しで出すので、それに合わせる）。
    static func doodle(latest: StoredDoodle?, upcoming: StoredDoodle?, presence: DoodlePresence, at now: Date) -> StoredDoodle? {
        if let upcoming, !upcoming.meta.isWaiting(at: now), presence != .gone { return upcoming }
        return latest
    }

    /// 時刻が来ていて、出す前に iCloud で確かめる一枚か。
    static func needsCheck(_ upcoming: StoredDoodle?, at now: Date) -> Bool {
        guard let upcoming else { return false }
        return !upcoming.meta.isWaiting(at: now)
    }

    /// 次に描き直しを頼む時刻。ふだんは1時間ごと。まだ届いていない一枚があれば、その時刻。
    /// 届く時刻の絵は前もって作っておかない（その時刻に確かめてから出す。取り消された一枚を出さないように）。
    static func nextReload(after now: Date, upcoming: StoredDoodle?) -> Date {
        let hourly = now.addingTimeInterval(60 * 60)
        guard let arrival = upcoming?.meta.deliverAt, arrival > now else { return hourly }
        return min(hourly, arrival)
    }
}
