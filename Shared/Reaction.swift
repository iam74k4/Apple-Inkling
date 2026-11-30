import CloudKit
import Foundation

/// 返事のスタンプ（要件 F-5）。♡・笑・ありがと の3つ。カップルは ♡ が中心（要件 G-3）。
/// 知らない値（新しい版で足したスタンプ）は読まずに飛ばす（要件 T-34）。
enum ReactionKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case heart
    case laugh
    case thanks

    var id: String { rawValue }

    /// 画面には記号だけを出す（要件 D-8）。
    var symbol: String {
        switch self {
        case .heart: "heart.fill"
        case .laugh: "face.smiling.inverse"
        case .thanks: "hands.and.sparkles.fill"
        }
    }

    /// VoiceOver と長押しの拡大表示で読む名前。
    var name: String {
        switch self {
        case .heart: "ハート"
        case .laugh: "笑"
        case .thanks: "ありがと"
        }
    }
}

/// 一枚への返事1つ（要件 F-5・T-3）。同じ人が同じ一枚に同じスタンプを付けるのは1つだけなので、
/// 一枚・スタンプ・付けた人の3つから記録の名前を決める（何度押しても、どの端末から押しても1つになる）。
struct StoredReaction: Codable, Hashable, Identifiable, Sendable {
    var doodleID: UUID
    var kind: ReactionKind
    /// 付けた人の iCloud のユーザーの記録の名前。
    var fromID: String
    var groupID: UUID
    var createdAt: Date

    var id: String { Self.recordName(doodleID: doodleID, kind: kind, fromID: fromID) }

    static let prefix = "reaction."

    static func recordName(doodleID: UUID, kind: ReactionKind, fromID: String) -> String {
        "\(prefix)\(doodleID.uuidString).\(kind.rawValue).\(fromID)"
    }
}

/// 返事の記録の形（iCloud の Reaction）。アプリと、ウィジェットの ♡ ボタンの両方が書く。
enum ReactionRecord {
    static let type = "Reaction"

    enum Field {
        static let doodleID = "doodleID"
        static let kind = "kind"
        static let fromID = "fromID"
        static let createdAt = "createdAt"
    }

    static func recordID(_ reaction: StoredReaction, in zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: reaction.id, zoneID: zoneID)
    }

    static func isReaction(_ recordID: CKRecord.ID) -> Bool {
        recordID.recordName.hasPrefix(StoredReaction.prefix)
    }

    static func fill(_ record: CKRecord, with reaction: StoredReaction) {
        record[Field.doodleID] = reaction.doodleID.uuidString
        record[Field.kind] = reaction.kind.rawValue
        record[Field.fromID] = reaction.fromID
        record[Field.createdAt] = reaction.createdAt
    }

    /// 知らないスタンプや、欄が欠けた記録は読まない。
    static func reaction(from record: CKRecord, groupID: UUID) -> StoredReaction? {
        guard record.recordType == type,
              let doodleID = (record[Field.doodleID] as? String).flatMap(UUID.init(uuidString:)),
              let kind = (record[Field.kind] as? String).flatMap(ReactionKind.init(rawValue:)),
              let fromID = record[Field.fromID] as? String, !fromID.isEmpty
        else { return nil }
        return StoredReaction(
            doodleID: doodleID,
            kind: kind,
            fromID: fromID,
            groupID: groupID,
            createdAt: record.creationDate ?? record[Field.createdAt] as? Date ?? .now
        )
    }
}

/// 返事の写し（App Group の reactions.json）。アプリが書き、ウィジェットは読む（♡ を付けたかを出すため。要件 T-26）。
struct ReactionStore: Sendable {
    let url: URL

    static var standard: ReactionStore? {
        SharedStore.directory.map { ReactionStore(url: $0.appending(path: "reactions.json")) }
    }

    /// 読めない1件があっても、ほかの返事は読む。
    func all() -> [StoredReaction] {
        guard let data = try? Data(contentsOf: url),
              let items = try? DoodleFile.decoder().decode([Lenient<StoredReaction>].self, from: data)
        else { return [] }
        return items.compactMap(\.value)
    }

    func add(_ reaction: StoredReaction) {
        var items = all().filter { $0.id != reaction.id }
        items.append(reaction)
        save(items)
    }

    func remove(id: String) {
        let items = all()
        let kept = items.filter { $0.id != id }
        if kept.count != items.count { save(kept) }
    }

    func removeAll(where shouldRemove: (StoredReaction) -> Bool) {
        let items = all()
        let kept = items.filter { !shouldRemove($0) }
        if kept.count != items.count { save(kept) }
    }

    /// その返事をいま付けているか。アプリがまだ読んでいない、ウィジェットの ♡ ボタンの操作も重ねて見る。
    func isOn(_ reaction: StoredReaction, outbox: [ReactionChange] = ReactionOutbox.pending().map(\.change)) -> Bool {
        var on = all().contains { $0.id == reaction.id }
        for change in outbox where change.reaction.id == reaction.id {
            on = change.added
        }
        return on
    }

    private func save(_ items: [StoredReaction]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? DoodleFile.encoder().encode(items).write(to: url, options: .atomic)
    }
}

/// ウィジェットの ♡ ボタンで付けた・外した返事1つ。
struct ReactionChange: Codable, Sendable {
    var reaction: StoredReaction
    var added: Bool
    var at: Date
    /// ウィジェットが iCloud に送れたか。送れていなければ、アプリが送る。
    var sent: Bool
}

/// ウィジェットの ♡ ボタン（別のプロセス）が置いていく操作（App Group の reaction-outbox）。
/// アプリは次に動いたときに読んで、写しと iCloud に入れ、ファイルを消す（要件 T-13・T-26）。
/// 1つの操作を1つのファイルにして、ウィジェットが書いている間にアプリが消しても取りこぼさないようにする。
enum ReactionOutbox {
    static var directory: URL? {
        SharedStore.directory?.appending(path: "reaction-outbox", directoryHint: .isDirectory)
    }

    static func put(_ change: ReactionChange) {
        guard let directory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = "\(Int64(change.at.timeIntervalSince1970 * 1000))-\(UUID().uuidString).json"
        try? DoodleFile.encoder().encode(change).write(to: directory.appending(path: name), options: .atomic)
    }

    /// 古い順。
    static func pending() -> [(url: URL, change: ReactionChange)] {
        guard let directory,
              let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return [] }
        let decoder = DoodleFile.decoder()
        return urls
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url), let change = try? decoder.decode(ReactionChange.self, from: data) else { return nil }
                return (url, change)
            }
            .sorted { $0.change.at < $1.change.at }
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

/// ウィジェットの操作1つを、写しと iCloud に入れるときの段取り（要件 T-13・T-26）。
struct ReactionPlan: Equatable, Sendable {
    /// 写しに残すか（false なら写しから外す）。
    var keep: Bool
    /// アプリから iCloud に送る変更。nil なら送らない（ウィジェットが送り済み）。true は保存、false は削除。
    var send: Bool?

    /// doodleExists は、その一枚がまだこの端末の綴りにあるか。
    /// 消えた一枚への ♡（ウィジェットで押した直後に取り消された、など）は残さず、ウィジェットが書いた記録も消す。
    /// どちらの向きでも、前の操作でまだ送っていない逆の変更は、呼ぶ側が外す（あとから送られて元に戻らないように）。
    static func make(for change: ReactionChange, doodleExists: Bool) -> ReactionPlan {
        let keep = change.added && doodleExists
        if keep != change.added { return ReactionPlan(keep: false, send: false) }
        return ReactionPlan(keep: keep, send: change.sent ? nil : keep)
    }
}
