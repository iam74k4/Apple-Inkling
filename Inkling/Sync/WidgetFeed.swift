import Foundation
import WidgetKit

/// ウィジェットに出す一枚を決めて、App Group に置く（要件 F-3・T-26）。
/// 相手がいるグループがあれば、相手が描いた最新の一枚。なければ、ひとり使いの自分の一枚（要件 F-13）。
/// 自分が相手に送った一枚は、自分のウィジェットには出さない（相手のウィジェットに出る）。
/// 時刻を決めて送られた相手の一枚は、その時刻になるまで出さない（要件 F-21・T-38）。
enum WidgetFeed {
    static func pick(from doodles: [StoredDoodle], groups: [CloudGroup], me: String?, now: Date = .now) -> StoredDoodle? {
        let paired = Set(groups.filter { $0.kind != .solo && $0.isPaired }.map(\.id))
        if !paired.isEmpty {
            return partnerDoodles(doodles, paired: paired, me: me)
                .filter { !$0.meta.isWaiting(at: now) }
                .max { $0.meta.arrivesAt < $1.meta.arrivesAt }
        }
        return doodles
            .filter { ($0.meta.groupID ?? DoodleGroup.solo.id) == DoodleGroup.solo.id }
            .max { $0.meta.sentAt < $1.meta.sentAt }
    }

    /// まだ届いていない相手の一枚のうち、いちばん早く届くもの。ウィジェットはその時刻に、アプリを待たずに切り替える。
    static func upcoming(from doodles: [StoredDoodle], groups: [CloudGroup], me: String?, now: Date = .now) -> StoredDoodle? {
        let paired = Set(groups.filter { $0.kind != .solo && $0.isPaired }.map(\.id))
        return partnerDoodles(doodles, paired: paired, me: me)
            .filter { $0.meta.isWaiting(at: now) }
            .min { $0.meta.arrivesAt < $1.meta.arrivesAt }
    }

    private static func partnerDoodles(_ doodles: [StoredDoodle], paired: Set<UUID>, me: String?) -> [StoredDoodle] {
        doodles.filter { doodle in
            guard let groupID = doodle.meta.groupID else { return false }
            return paired.contains(groupID) && !doodle.meta.isMine(me: me)
        }
    }

    /// 選び直して、変わったときだけ書いてウィジェットを描き直させる。
    static func refresh(groups: [CloudGroup], me: String?, store: HistoryStore? = .standard, now: Date = .now) {
        let doodles = store?.all() ?? []
        let next = pick(from: doodles, groups: groups, me: me, now: now)
        let nextUpcoming = upcoming(from: doodles, groups: groups, me: me, now: now)
        let current = SharedStore.loadLatest()
        let currentUpcoming = SharedStore.loadUpcoming()
        if current?.meta == next?.meta, currentUpcoming?.meta == nextUpcoming?.meta { return }
        if let next {
            try? SharedStore.saveLatest(next)
        } else {
            SharedStore.clearLatest()
        }
        SharedStore.saveUpcoming(nextUpcoming)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
