import Foundation

/// グループの種類（要件 G-2・G-3）。最初の版は、2人のグループ（いくつでも）とひとり使いだけ（要件 F-1・P-3）。
/// 2人のグループは、恋人に限らず親友とも家族とも使うので「ふたり」と呼ぶ。保存してある値は `couple` のまま。
enum GroupKind: String, Codable, CaseIterable, Sendable {
    case solo
    case couple
    case friends
    case family

    var label: String {
        switch self {
        case .solo: "ひとり使い"
        case .couple: "ふたり"
        case .friends: "友達"
        case .family: "家族"
        }
    }

    /// 入れる人数の上限（要件 G-2）。
    var maxMembers: Int {
        switch self {
        case .solo: 1
        case .couple: 2
        case .friends, .family: 8
        }
    }

    /// 知らない値（新しい版で足した種類など）は、2人のグループとして読む。
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = GroupKind(rawValue: raw) ?? .couple
    }
}

/// 一枚を送り合う単位（要件 G-1）。1対1も「2人のグループ」として同じ形で持つ。
/// M2 からは、グループごとに iCloud の共有ゾーンを1つ持つ（要件 T-2）。
struct DoodleGroup: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var kind: GroupKind

    /// ひとり使い（要件 F-13）。描いた一枚を自分のウィジェットに置く。試作はこのグループだけで動く。
    static let solo = DoodleGroup(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        name: "自分",
        kind: .solo
    )
}
