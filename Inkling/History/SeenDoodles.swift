import Foundation

/// 相手の絵を開いたか（新しく届いた絵の印を出すため。要件 F-7・R-1）。
/// 開いた絵の ID をこの端末に覚えておく。この仕組みを入れる前に届いていた絵は、開いたものとして扱う。
struct SeenDoodles {
    let defaults: UserDefaults

    private static let idsKey = "seenDoodleIDs"
    private static let sinceKey = "seenDoodlesSince"
    /// 覚えておく数の上限（古いものから忘れる。忘れた絵は、届いてから日がたっているので印は要らない）。
    private static let limit = 500

    init(defaults: UserDefaults = .standard, now: Date = .now) {
        self.defaults = defaults
        if defaults.object(forKey: Self.sinceKey) == nil {
            defaults.set(now, forKey: Self.sinceKey)
        }
    }

    private var since: Date {
        defaults.object(forKey: Self.sinceKey) as? Date ?? .distantPast
    }

    private var ids: [String] {
        defaults.stringArray(forKey: Self.idsKey) ?? []
    }

    /// まだ開いていない、相手の絵か。
    func isNew(_ doodle: StoredDoodle, me: String?) -> Bool {
        guard !doodle.meta.isMine(me: me), doodle.meta.arrivesAt >= since else { return false }
        return !ids.contains(doodle.id.uuidString)
    }

    func markSeen(_ id: UUID) {
        var current = ids
        guard !current.contains(id.uuidString) else { return }
        current.append(id.uuidString)
        if current.count > Self.limit { current.removeFirst(current.count - Self.limit) }
        defaults.set(current, forKey: Self.idsKey)
    }
}
