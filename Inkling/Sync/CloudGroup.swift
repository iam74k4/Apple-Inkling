import CloudKit
import Foundation

/// iCloud の共有ゾーンを1つ持つグループ（要件 T-2・G-1）。
/// ゾーンの名前に種類とグループの ID を入れる（例：couple.6F1C…）。相手の端末でも、ゾーンの名前だけで同じグループだと分かる。
struct CloudGroup: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var kind: GroupKind
    /// ゾーンの持ち主。自分が作ったグループなら CKCurrentUserDefaultName。
    var ownerName: String
    /// 招待のリンク。作った人だけが持ち、相手が参加するまで出す。
    var shareURL: URL?
    /// メンバー（それぞれの Device の記録から分かった人）。自分も入る。
    var members: [Member] = []
    var createdAt: Date
    /// 相手が参加した日時。まだなら nil（作った人が相手を待っている間）。
    var pairedAt: Date?

    /// メンバー1人。名前と、置いているウィジェットの寸法（要件 D-2・T-30）。
    struct Member: Codable, Hashable, Sendable {
        /// iCloud のユーザーの記録の名前。
        var id: String
        var name: String
        /// WidgetPlacement の rawValue ごとの、いま置いているウィジェットの絵が入る枠。
        var widgetSizes: [String: WidgetSizeRecord] = [:]
        var updatedAt: Date
        /// 朝の時刻（0 時からの分）と端末のタイムゾーン（要件 F-21）。前の版の端末には無い。
        var morningMinutes: Int? = nil
        var timeZone: String? = nil
        /// 中継の宛先（その人の端末の App Attest の鍵の ID）と、どちらの中継か（要件 T-3・T-24）。前の版の端末には無い。
        /// 最初の版は iPhone だけなので、いちばん新しく書いた端末の鍵だけを持つ。
        var relayKeyID: String? = nil
        var relayEnvironment: String? = nil
    }

    init(id: UUID, kind: GroupKind, ownerName: String, createdAt: Date) {
        self.id = id
        self.kind = kind
        self.ownerName = ownerName
        self.createdAt = createdAt
    }

    /// ゾーンの ID から作る。Inkling のゾーンでなければ nil。
    init?(zoneID: CKRecordZone.ID, createdAt: Date = .now) {
        guard let (kind, id) = Self.parse(zoneName: zoneID.zoneName) else { return nil }
        self.init(id: id, kind: kind, ownerName: zoneID.ownerName, createdAt: createdAt)
    }

    var isOwner: Bool { ownerName == CKCurrentUserDefaultName }
    var isPaired: Bool { pairedAt != nil }
    var zoneName: String { Self.zoneName(kind: kind, id: id) }
    var zoneID: CKRecordZone.ID { CKRecordZone.ID(zoneName: zoneName, ownerName: ownerName) }

    /// 相手（自分でないメンバー）。2人のグループでは1人。
    /// 自分が誰かまだ分からないときは nil（自分の Device を相手と取り違えないように）。
    func partner(me: String?) -> Member? {
        guard let me else { return nil }
        return members.first { $0.id != me }
    }

    /// 相手の iCloud のユーザーの記録の名前。招かれたグループでは、ゾーンの持ち主が相手。
    /// 自分が作ったグループでは、相手の Device の記録が届くまで分からない（nil）。
    func partnerID(me: String?) -> String? {
        isOwner ? partner(me: me)?.id : ownerName
    }

    /// 描く画面の宛先に出す形（要件 G-5）。2人のグループは相手の名前で呼ぶ。
    func doodleGroup(me: String?) -> DoodleGroup {
        DoodleGroup(id: id, name: partner(me: me)?.name ?? "相手", kind: kind)
    }

    /// 相手がいま置いているウィジェットの寸法（紙の形と見え方の見本を合わせる。要件 D-2）。
    /// 知らない置き場所（新しい版で足したもの）は飛ばす。
    func partnerWidgetSizes(me: String?) -> [WidgetPlacement: WidgetSizeRecord] {
        var result: [WidgetPlacement: WidgetSizeRecord] = [:]
        for (key, value) in partner(me: me)?.widgetSizes ?? [:] {
            if let placement = WidgetPlacement(rawValue: key) { result[placement] = value }
        }
        return result
    }

    /// 相手に「朝に届ける」ときの時刻（要件 F-21）。相手が決めた朝の時刻を、相手の土地の時刻で数える。
    /// 相手の端末がまだ知らせていなければ、7:00 をこの端末の時刻で数える。
    func partnerMorning(me: String?, after now: Date) -> Date {
        let partner = partner(me: me)
        let timeZone = partner?.timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
        return NoteTime.nextMorning(after: now, minutes: partner?.morningMinutes ?? NoteTime.defaultMorningMinutes, in: timeZone)
    }

    /// 知らせを送る相手の鍵の ID（自分でないメンバーで、同じ中継につないでいる人）。要件 T-7・T-31。
    func relayKeys(me: String?, environment: String) -> [String] {
        guard let me, isPaired else { return [] }
        return members
            .filter { $0.id != me && $0.relayEnvironment == environment }
            .compactMap(\.relayKeyID)
    }

    mutating func upsert(_ member: Member) {
        if let index = members.firstIndex(where: { $0.id == member.id }) {
            // 同じ人の別の端末から古い記録が届いても、新しいほうを残す。
            if members[index].updatedAt <= member.updatedAt { members[index] = member }
        } else {
            members.append(member)
        }
    }

    static func zoneName(kind: GroupKind, id: UUID) -> String {
        "\(kind.rawValue).\(id.uuidString)"
    }

    static func parse(zoneName: String) -> (GroupKind, UUID)? {
        let parts = zoneName.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2, let kind = GroupKind(rawValue: parts[0]), kind != .solo, let id = UUID(uuidString: parts[1]) else { return nil }
        return (kind, id)
    }
}

/// 相手を足すときの決まり（要件 F-1）。相手は何人でも持てるが、どの相手とも2人ずつ（2人のグループ）。
enum PairRules {
    /// 2人のグループの数の上限（仮）。相手を待っている招待も数える。
    static let maxPairs = 20

    /// 2人のグループをもう1つ持てるか。zoneName のゾーンは数えない（いま受け入れるゾーンを二重に数えないように）。
    static func canAdd(to groups: some Sequence<CloudGroup>, except zoneName: String? = nil) -> Bool {
        groups.filter { $0.kind == .couple && $0.zoneName != zoneName }.count < maxPairs
    }

    /// 招待した人（そのゾーンの持ち主）と、もう別のグループでつながっているか。
    /// 同じ2人の間にグループが2つでき、同じ名前の宛先が2つ並ぶのを防ぐ。
    static func isConnected(with inviter: String, in groups: some Sequence<CloudGroup>, me: String?, except zoneName: String) -> Bool {
        groups.contains { $0.isPaired && $0.zoneName != zoneName && $0.partnerID(me: me) == inviter }
    }
}

/// グループの一覧をこの端末に残す（アプリを開いた直後、iCloud に聞く前から宛先を出せるように）。
struct GroupStore: Sendable {
    let url: URL

    static var standard: GroupStore? {
        guard let directory = CloudFiles.directory else { return nil }
        return GroupStore(url: directory.appending(path: "groups.json"))
    }

    /// 読めない1件があっても、ほかのグループは読む。
    func load() -> [CloudGroup] {
        guard let data = try? Data(contentsOf: url),
              let items = try? DoodleFile.decoder().decode([Lenient<CloudGroup>].self, from: data)
        else { return [] }
        return items.compactMap(\.value)
    }

    func save(_ groups: [CloudGroup]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try DoodleFile.encoder().encode(groups).write(to: url, options: .atomic)
    }
}

/// iCloud まわりの小さなファイルを置く場所（Application Support の cloud）。
enum CloudFiles {
    static var directory: URL? {
        guard let base = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ) else { return nil }
        return base.appending(path: "cloud", directoryHint: .isDirectory)
    }
}
