import CloudKit
import Foundation
import UserNotifications
import WidgetKit

/// 通知サービス拡張（要件 T-9）。中継から届いた通知（仮の文「絵が届きました」）を、出る前に書き直す。
/// - 投函: iCloud から一枚を取り、App Group に置いてウィジェットを描き直させ、送った人の名前と小さな絵を通知に付ける
/// - スタンプ: 付けた人の名前とスタンプを文にする（名前はアプリが App Group に置いた写しから読む）
/// 中継を通るのは記録の ID だけなので（要件 T-8）、名前も絵もここで iCloud と App Group から取る。
/// 同期の控え（CKSyncEngine）は開かず、記録1つを直に取る（要件 T-26）。
/// 取れなかったときは、中継の仮の文のまま出す（通知を消すことはできない）。
final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    private let lock = NSLock()
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var content: UNMutableNotificationContent?
    private var work: Task<Void, Never>?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        let content = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        lock.withLock {
            self.contentHandler = contentHandler
            self.content = content
        }
        guard let note = RelayNote(userInfo: request.content.userInfo) else {
            finish(with: nil)
            return
        }
        let task = Task { [weak self] in
            let composed = await NotificationComposer.compose(note)
            self?.finish(with: composed)
        }
        lock.withLock { work = task }
    }

    /// 持ち時間（約30秒）が尽きる前に呼ばれる。取れたところまでで出す（取れていなければ仮の文のまま）。
    override func serviceExtensionTimeWillExpire() {
        lock.withLock { work }?.cancel()
        finish(with: nil)
    }

    /// 1回だけ通知を渡す（取り終えたときと、持ち時間が尽きたときの、早いほう）。
    private func finish(with composed: NotificationComposer.Composed?) {
        let taken: (((UNNotificationContent) -> Void), UNMutableNotificationContent)? = lock.withLock {
            guard let handler = contentHandler, let content else { return nil }
            contentHandler = nil
            return (handler, content)
        }
        guard let (handler, content) = taken else { return }
        if let composed {
            content.title = composed.text.title
            content.body = composed.text.body
            if let url = composed.thumbnail,
               let attachment = try? UNNotificationAttachment(identifier: "doodle", url: url, options: [UNNotificationAttachmentOptionsTypeHintKey: "public.png"]) {
                content.attachments = [attachment]
            }
        }
        handler(content)
    }
}

/// 知らせ1つから、通知の文と小さな絵を作る。投函なら、App Group の最新の一枚も直す。
enum NotificationComposer {
    struct Composed: Sendable {
        var text: RelayNoteText.Text
        /// 通知に添える小さな絵（一時ファイル。通知に付けると、システムが引き取る）。
        var thumbnail: URL?
    }

    /// 送る側は iCloud への保存と中継への依頼を同時に出すので、知らせのほうが先に着くことがある（要件 R-5）。
    /// まだ見えなければ、この間をおいて取り直す（合わせて約6秒）。
    static let retryDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(3)]

    /// 中継から届く知らせの時刻と、送った人の端末が決めた時刻のずれを、どこまで見逃すか（要件 T-38）。
    static let deliveryTolerance: TimeInterval = 60

    static func compose(_ note: RelayNote) async -> Composed? {
        guard let context = SharedStore.loadCloudContext(), let zone = context.zone(for: note.groupID) else { return nil }
        switch note.kind {
        case .post:
            return await post(note, zone: zone, me: context.me)
        case .stamp:
            guard let stamp = note.stamp else { return nil }
            return Composed(text: RelayNoteText.stamp(stamp.kind, from: zone.names?[stamp.fromID]), thumbnail: nil)
        case .delete, .unpair:
            // 通知は出ない（中継はアプリを起こすプッシュで送る）。ここに来ても、文は変えない。
            return nil
        }
    }

    private static func post(_ note: RelayNote, zone: CloudContext.Zone, me: String?) async -> Composed? {
        guard let doodleID = note.doodleID,
              let record = await fetch(DoodleRecordID.make(doodleID, in: zone.zoneID), zone: zone),
              let doodle = DoodleRecord.doodle(from: record, groupID: note.groupID, me: me),
              !doodle.meta.isMine(me: me)
        else { return nil }
        place(doodle, at: .now)
        let hide = SharedStore.settings().hideWhenLocked
        return Composed(
            text: RelayNoteText.post(doodle.meta, hideWords: hide),
            // ロック中は隠す設定なら、通知にも絵を付けない（ロック画面に出るため。要件 D-6）。
            thumbnail: hide ? nil : thumbnail(of: doodle)
        )
    }

    /// 記録1つを取る。まだ見えなければ、少しおいて取り直す（要件 R-5）。
    private static func fetch(_ recordID: CKRecord.ID, zone: CloudContext.Zone) async -> CKRecord? {
        guard let identifier = Bundle.main.object(forInfoDictionaryKey: "InklingCloudContainer") as? String,
              identifier.hasPrefix("iCloud.")
        else { return nil }
        let database = zone.database(in: CKContainer(identifier: identifier))
        for delay in [Duration.zero] + retryDelays {
            if delay > .zero {
                do { try await Task.sleep(for: delay) } catch { return nil }
            }
            do {
                return try await database.record(for: recordID)
            } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
                // 解除されたグループ。取り直しても出てこない。
                return nil
            } catch {
                // まだ見えない（unknownItem）か、つながりが悪い。取り直す。
                continue
            }
        }
        return nil
    }

    /// ウィジェットの一枚を直す（要件 T-9・F-3）。アプリの WidgetFeed と同じ決まりで、届いた時刻がいちばん新しい一枚を出す。
    /// 時刻を決めて送られ、まだ時刻の来ていない一枚は、届く時刻の一枚（upcoming）として置く（要件 T-38）。
    /// 綴り（HistoryStore）はアプリが次に動いたときに iCloud から写すので、ここでは触らない。
    static func place(_ doodle: StoredDoodle, at now: Date) {
        if doodle.meta.isWaiting(at: now.addingTimeInterval(deliveryTolerance)) {
            let current = SharedStore.loadUpcoming()
            if current == nil || doodle.meta.arrivesAt < current!.meta.arrivesAt {
                SharedStore.saveUpcoming(doodle)
            }
        } else {
            let current = SharedStore.loadLatest()
            if current == nil || current!.meta.arrivesAt <= doodle.meta.arrivesAt {
                try? SharedStore.saveLatest(doodle)
            }
            if SharedStore.loadUpcoming()?.id == doodle.id {
                SharedStore.saveUpcoming(nil)
            }
        }
        // 中継のウィジェットのプッシュが先に着いて、古い一枚のまま描かれていることがあるので、ここでも描き直させる。
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 通知に添える小さな絵。紙の色を地に敷く（暗い表示でも線が見えるように）。
    private static func thumbnail(of doodle: StoredDoodle) -> URL? {
        let meta = doodle.meta
        // 通知の拡張は使えるメモリが小さいので、長い辺が 600 ピクセルほどに収まる倍率で描く。
        let longest = max(meta.canvasWidth, meta.canvasHeight, 1)
        let scale = min(3, max(1, 600 / longest))
        let image = DrawingRenderer.photo(of: doodle.drawing, texts: meta.texts, canvasSize: meta.canvasSize, scale: scale)
        guard let data = image.pngData() else { return nil }
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
