import Foundation
import UserNotifications

/// 通知センターに残っている、中継の通知の片づけ（要件 F-8）。
/// 取り消した一枚の通知が、小さな絵つきのまま相手の通知センターに残らないように、その一枚の通知（投函とスタンプ）を消す。
/// 解除したふたりの通知も消す。
enum DeliveredNotes {
    /// 消す通知の ID。一枚を指す知らせ（投函・スタンプ）はその一枚が doodleIDs にあれば、どの知らせもグループが groupIDs にあれば消す。
    static func identifiers(in delivered: [(identifier: String, note: RelayNote?)], doodleIDs: Set<UUID>, groupIDs: Set<UUID>) -> [String] {
        delivered.compactMap { item in
            guard let note = item.note else { return nil }
            if groupIDs.contains(note.groupID) { return item.identifier }
            if let doodleID = note.doodleID, doodleIDs.contains(doodleID) { return item.identifier }
            return nil
        }
    }

    static func remove(doodleIDs: Set<UUID> = [], groupIDs: Set<UUID> = []) async {
        guard !doodleIDs.isEmpty || !groupIDs.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications().map { notification in
            (identifier: notification.request.identifier, note: RelayNote(userInfo: notification.request.content.userInfo))
        }
        let ids = identifiers(in: delivered, doodleIDs: doodleIDs, groupIDs: groupIDs)
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }
}
