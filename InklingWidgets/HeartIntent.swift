import AppIntents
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
        // 出ている一枚は、最新の一枚か、時刻が来た一枚のどちらか（確かめる前は最新の一枚を出していることがある）。
        guard let id = UUID(uuidString: doodleID),
              let doodle = [SharedStore.loadUpcoming(), SharedStore.loadLatest()]
                  .compactMap({ $0 })
                  .first(where: { $0.id == id && !$0.meta.isWaiting(at: now) }),
              let groupID = doodle.meta.groupID,
              let context = SharedStore.loadCloudContext(), let me = context.me,
              let zone = context.zone(for: groupID),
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
