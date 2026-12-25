import CloudKit
import Foundation

/// iCloud に送れなかった記録を、どう扱うか（要件 R-5・T-4・T-21）。
/// CKSyncEngine は、つながらない・混んでいるときだけ自分で送り直す。それ以外の失敗は送り直さないので、
/// 一枚は「送れなかった」と印を付けて、利用者がもう一度送れるようにする。
enum SendFailure: Equatable, Sendable {
    /// CKSyncEngine があとで送り直す（何もしない）。
    case retryLater
    /// サーバーの版のほうが新しい（版の印を新しくして書き直す・サーバーの中身を入れる）。
    case conflict
    /// 記録が無い（版の印を捨てて書き直す）。
    case unknownItem
    /// ゾーンが無い（解除された）。
    case zoneGone
    /// 送り直しても届かない。画面に理由を出し、一枚に「送れなかった」の印を付ける。
    case failed(String)

    static func classify(_ code: CKError.Code) -> SendFailure {
        switch code {
        case .serverRecordChanged:
            .conflict
        case .unknownItem:
            .unknownItem
        case .zoneNotFound, .userDeletedZone:
            .zoneGone
        case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .requestRateLimited,
             .notAuthenticated, .accountTemporarilyUnavailable, .operationCancelled:
            .retryLater
        case .quotaExceeded:
            // 招いた人の iCloud がいっぱいだと、ふたりとも書けない（要件 T-21）。
            .failed("招待した人の iCloud の空きが足りないため、送れませんでした。")
        case .limitExceeded:
            .failed("絵が大きすぎて送れませんでした。")
        default:
            .failed("送れなかった絵があります。")
        }
    }

    /// ゾーンが消えていたときに出す知らせ。
    /// 招かれた側でゾーンが消えたのは、作った相手が解除したとき。作った側のゾーンが消えたのは、
    /// 自分（別の端末を含む）が消したときなので、「相手が解除しました」とは出さない。
    static func zoneGoneNotice(isOwner: Bool, partner: String? = nil) -> String? {
        isOwner ? nil : leftNotice(partner: partner)
    }

    /// 相手が解除したときの知らせ。相手は何人もいるので、誰が解除したかを名前で書く（要件 F-1・T-18）。
    /// 名前がまだ分からなければ「相手」。
    static func leftNotice(partner: String?) -> String {
        let name = partner?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "\(name.isEmpty ? "相手" : name)が解除しました。"
    }

    /// まだ読まれていない知らせに、新しい知らせを足す（続けて2人が解除したときに、後の知らせで前の知らせを消さない）。
    static func appending(_ notice: String, to current: String?) -> String {
        guard let current, !current.isEmpty else { return notice }
        if current.split(separator: "\n").contains(Substring(notice)) { return current }
        return current + "\n" + notice
    }
}

/// 一枚の大きさの上限（要件 T-4）。CloudKit の記録は 1MB までなので、線のデータを小さく区切る。
enum DoodleLimits {
    static let maxDrawingBytes = 200 * 1024

    static func fits(drawingBytes: Int) -> Bool {
        drawingBytes <= maxDrawingBytes
    }
}

/// 送れなかった一枚の ID（Application Support の cloud/failed-doodles.json）。
/// CloudSync が書き、綴りの画面が読んで「送れなかった」の印を出す。もう一度送れたら外す。
struct FailedSends: Sendable {
    let url: URL

    static var standard: FailedSends? {
        CloudFiles.directory.map { FailedSends(url: $0.appending(path: "failed-doodles.json")) }
    }

    func all() -> Set<UUID> {
        guard let data = try? Data(contentsOf: url),
              let ids = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return Set(ids.compactMap(UUID.init(uuidString:)))
    }

    func insert(_ id: UUID) {
        var ids = all()
        guard ids.insert(id).inserted else { return }
        save(ids)
    }

    func remove(_ id: UUID) {
        var ids = all()
        guard ids.remove(id) != nil else { return }
        save(ids)
    }

    private func save(_ ids: Set<UUID>) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(ids.map(\.uuidString).sorted()).write(to: url, options: .atomic)
    }
}
