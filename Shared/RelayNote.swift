import Foundation

/// 中継から届いた知らせの中身（要件 T-7・T-8）。通るのは、用件・グループの ID・記録の名前だけ。
/// 名前や絵は通さないので、通知の文と小さな絵は、受け取った端末が iCloud から取って書く（要件 T-9）。
/// アプリ（開いている間の知らせ・押した通知）と通知サービス拡張の両方が読む。
struct RelayNote: Sendable, Equatable {
    enum Kind: String, Sendable, CaseIterable {
        case post
        case stamp
        case delete
        case unpair
    }

    var kind: Kind
    var groupID: UUID
    /// 記録の名前（一枚の ID か、返事の記録の名前）。解除では空。
    var record: String

    /// 中継が通知に載せる鍵（relay/src/apns.ts の inkling）。
    static let payloadKey = "inkling"

    init(kind: Kind, groupID: UUID, record: String) {
        self.kind = kind
        self.groupID = groupID
        self.record = record
    }

    /// 通知の userInfo から読む。中継の知らせでなければ nil。
    init?(userInfo: [AnyHashable: Any]) {
        guard let payload = userInfo[Self.payloadKey] as? [String: Any],
              let kind = (payload["kind"] as? String).flatMap(Kind.init(rawValue:)),
              let groupID = (payload["group"] as? String).flatMap(UUID.init(uuidString:))
        else { return nil }
        self.init(kind: kind, groupID: groupID, record: payload["record"] as? String ?? "")
    }

    /// その知らせが指す一枚。投函はその一枚、スタンプは返事を付けた一枚。
    var doodleID: UUID? {
        switch kind {
        case .post, .delete:
            return UUID(uuidString: record)
        case .stamp:
            // 返事の記録の名前は「reaction.<一枚の ID>.<スタンプ>.<付けた人>」（StoredReaction.recordName）。
            guard record.hasPrefix(StoredReaction.prefix) else { return nil }
            let rest = record.dropFirst(StoredReaction.prefix.count)
            return rest.split(separator: ".", maxSplits: 1).first.flatMap { UUID(uuidString: String($0)) }
        case .unpair:
            return nil
        }
    }

    /// スタンプの知らせの、付けたスタンプと付けた人（返事の記録の名前から読む）。
    /// 通知の文に要るのはこの2つだけなので、通知サービス拡張は返事の記録を iCloud に取りに行かない。
    var stamp: (kind: ReactionKind, fromID: String)? {
        guard kind == .stamp, record.hasPrefix(StoredReaction.prefix) else { return nil }
        let parts = record.dropFirst(StoredReaction.prefix.count).split(separator: ".", maxSplits: 2)
        guard parts.count == 3,
              UUID(uuidString: String(parts[0])) != nil,
              let kind = ReactionKind(rawValue: String(parts[1])),
              !parts[2].isEmpty
        else { return nil }
        return (kind, String(parts[2]))
    }

    /// 通知を押したときに開く先（要件 F-20 と同じく、その一枚を描いた順に見せる）。
    var openURL: URL? {
        doodleID.flatMap { URL(string: "inkling://doodle/\($0.uuidString)") }
    }
}

/// 通知の文（要件 T-8・T-9）。中継の仮の文（「絵が届きました」）を、受け取った端末が名前つきに書き直す。
enum RelayNoteText {
    struct Text: Equatable, Sendable {
        var title: String
        var body: String
    }

    /// 投函。題は送った人の名前。置いた文字があれば添える。ロック中は隠す設定なら、文字は出さない（要件 D-6）。
    static func post(_ meta: DoodleMeta, hideWords: Bool) -> Text {
        let words = meta.texts.map(\.text).filter { !$0.isEmpty }.joined(separator: "、")
        let body = hideWords || words.isEmpty ? "絵が届きました" : "絵が届きました「\(words)」"
        return Text(title: meta.from, body: body)
    }

    /// スタンプ。題は付けた人の名前（分からなければ「相手」）。
    static func stamp(_ kind: ReactionKind, from name: String?) -> Text {
        let name = name.flatMap { $0.isEmpty ? nil : $0 } ?? "相手"
        return Text(title: name, body: "あなたの絵に「\(kind.name)」が届きました")
    }
}
