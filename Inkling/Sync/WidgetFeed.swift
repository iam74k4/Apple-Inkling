import Foundation
import WidgetKit

/// ウィジェットに出す一枚を決めて、App Group に置く（要件 F-3・T-26）。
/// 相手がいるグループがあれば、相手が描いた最新の一枚。なければ、ひとり使いの自分の一枚（要件 F-13）。
/// 自分が相手に送った一枚は、自分のウィジェットには出さない（相手のウィジェットに出る）。
enum WidgetFeed {
    static func pick(from doodles: [StoredDoodle], groups: [CloudGroup], me: String?) -> StoredDoodle? {
        let paired = Set(groups.filter { $0.kind != .solo && $0.isPaired }.map(\.id))
        if !paired.isEmpty {
            return doodles
                .filter { doodle in
                    guard let groupID = doodle.meta.groupID else { return false }
                    return paired.contains(groupID) && !doodle.meta.isMine(me: me)
                }
                .max { $0.meta.sentAt < $1.meta.sentAt }
        }
        return doodles
            .filter { ($0.meta.groupID ?? DoodleGroup.solo.id) == DoodleGroup.solo.id }
            .max { $0.meta.sentAt < $1.meta.sentAt }
    }

    /// 選び直して、変わったときだけ書いてウィジェットを描き直させる。
    static func refresh(groups: [CloudGroup], me: String?, store: HistoryStore? = .standard) {
        let next = pick(from: store?.all() ?? [], groups: groups, me: me)
        let current = SharedStore.loadLatest()
        if current?.meta == next?.meta { return }
        if let next {
            try? SharedStore.saveLatest(next)
        } else {
            SharedStore.clearLatest()
        }
        WidgetCenter.shared.reloadAllTimelines()
    }
}
