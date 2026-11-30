import Observation
import UIKit

/// 綴りの状態（要件 F-7・F-8）。描く画面の上に並べる一枚と、その小さな絵を持つ。
@MainActor
@Observable
final class HistoryModel {
    private(set) var items: [StoredDoodle] = []
    /// いまウィジェットに出ている一枚。
    private(set) var latestID: UUID?
    private(set) var lastError: String?
    @ObservationIgnored private let store: HistoryStore?
    /// 小さな絵の作り置き。並べ直すたびに作り直さないように、一枚と明暗ごとに覚えておく。
    @ObservationIgnored private var thumbnails: [String: UIImage] = [:]

    /// いま並べているグループ（宛先）。ひとり使いの一枚と、ふたりの一枚を分けて並べる。
    var groupID: UUID = DoodleGroup.solo.id {
        didSet { if groupID != oldValue { reload() } }
    }
    /// 自分の iCloud のユーザーの記録の名前。相手の一枚と自分の一枚を見分ける。
    var me: String? {
        didSet { if me != oldValue { reload() } }
    }
    /// まだ届いていない一枚のうち、いちばん早く届く時刻（要件 F-21・T-38）。その時刻に並べ直す。
    /// 相手の一枚はその時刻に並び、自分の一枚はその時刻に「届く時刻」の印が外れる。
    private(set) var nextArrival: Date?
    /// 最後に並べ直した時刻。届くのを待っている印は、この時刻で出し分ける（並べ直したときに描き直されるように）。
    private(set) var listedAt: Date = .now

    init(store: HistoryStore? = .standard) {
        self.store = store
        reload()
    }

    /// 相手が時刻を決めて送った一枚は、その時刻まで並べない。自分の一枚は送った順、相手の一枚は届いた順に並べる。
    func reload(now: Date = .now) {
        let groupID = groupID
        let me = me
        let inGroup = (store?.all() ?? []).filter { ($0.meta.groupID ?? DoodleGroup.solo.id) == groupID }
        listedAt = now
        items = inGroup
            .filter { $0.meta.isVisible(me: me, at: now) }
            .sorted { $0.meta.sortDate(me: me) > $1.meta.sortDate(me: me) }
        nextArrival = inGroup
            .filter { $0.meta.isWaiting(at: now) }
            .compactMap(\.meta.deliverAt)
            .min()
        latestID = SharedStore.doodle(at: now)?.id
    }

    /// 投函した一枚を綴りに残す。残せなければ投函しない（相手にだけ届いて、自分の綴りに無い、を防ぐ）。
    func add(_ doodle: StoredDoodle) throws {
        try store?.add(doodle)
        if (doodle.meta.groupID ?? DoodleGroup.solo.id) == groupID {
            items.insert(doodle, at: 0)
            // 時刻を決めて送った一枚は、届く時刻に印を外す。
            if let deliverAt = doodle.meta.deliverAt, doodle.meta.isWaiting(at: .now) {
                nextArrival = min(nextArrival ?? deliverAt, deliverAt)
            }
        }
    }

    /// 取り消し（要件 F-8）。綴りから消す。ウィジェットの一枚は、呼ぶ側が WidgetFeed で選び直す。
    @discardableResult
    func remove(_ doodle: StoredDoodle) -> Bool {
        do {
            try store?.remove(doodle.id)
        } catch {
            lastError = "もう一度試してください。"
            return false
        }
        items.removeAll { $0.id == doodle.id }
        thumbnails = thumbnails.filter { !$0.key.hasPrefix(doodle.id.uuidString) }
        return true
    }

    /// ウィジェットの印を付け直す。
    func refreshLatest() {
        latestID = SharedStore.doodle(at: .now)?.id
    }

    func clearError() {
        lastError = nil
    }

    /// 綴りに並べる小さな絵。高さ height に収め、紙の色は並べる側で敷く。
    func thumbnail(for doodle: StoredDoodle, height: CGFloat, dark: Bool, scale: CGFloat) -> UIImage {
        let key = "\(doodle.id.uuidString)-\(dark)-\(Int(height))"
        if let cached = thumbnails[key] { return cached }
        let size = doodle.meta.canvasSize
        let target = CGSize(width: height * size.width / max(size.height, 1), height: height)
        let image = DrawingRenderer.image(
            of: doodle.drawing,
            texts: doodle.meta.texts,
            canvasSize: size,
            fitting: target,
            displayScale: scale,
            style: dark ? .dark : .light
        )
        thumbnails[key] = image
        return image
    }
}
