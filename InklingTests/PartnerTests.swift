import CloudKit
import Foundation
import PencilKit
import Testing
@testable import Inkling

/// 相手を何人でも持てる（要件 F-1・F-3・T-18）。iCloud には触らず、決まりと選び方だけを確かめる。
struct PartnerTests {
    /// 2人のグループ。owner を渡すと、その人に招かれたグループ。partner を渡すと、自分が作って、その人が参加したグループ。
    private func pair(owner: String = CKCurrentUserDefaultName, paired: Bool = true, partner: String? = nil, at seconds: TimeInterval = 0) -> CloudGroup {
        var group = CloudGroup(id: UUID(), kind: .couple, ownerName: owner, createdAt: Date(timeIntervalSince1970: seconds))
        if paired { group.pairedAt = Date(timeIntervalSince1970: seconds + 1) }
        if let partner {
            group.upsert(.init(id: "me", name: "たかし", updatedAt: Date(timeIntervalSince1970: seconds)))
            group.upsert(.init(id: partner, name: partner, updatedAt: Date(timeIntervalSince1970: seconds)))
        }
        return group
    }

    private func doodle(group: UUID?, fromID: String?, at seconds: TimeInterval) -> StoredDoodle {
        StoredDoodle(drawing: PKDrawing(), meta: DoodleMeta(id: UUID(), from: "x", fromID: fromID, sentAt: Date(timeIntervalSince1970: seconds),
                                                            shape: .small, canvasWidth: 100, canvasHeight: 100, groupID: group))
    }

    // MARK: 相手を足す決まり（要件 F-1）

    @Test func 相手がいても次の相手を足せる() {
        #expect(PairRules.canAdd(to: [CloudGroup]()))
        #expect(PairRules.canAdd(to: [pair(owner: "_aoi"), pair(partner: "_yuu")]))
    }

    @Test func 相手は上限まで() {
        let groups = (0..<PairRules.maxPairs - 1).map { pair(owner: "_friend\($0)", at: TimeInterval($0)) }
        #expect(PairRules.canAdd(to: groups))
        // 相手を待っている招待も数える。
        #expect(!PairRules.canAdd(to: groups + [pair(paired: false)]))
    }

    @Test func 受け入れるゾーンは二重に数えない() {
        let groups = (0..<PairRules.maxPairs).map { pair(owner: "_friend\($0)", at: TimeInterval($0)) }
        #expect(!PairRules.canAdd(to: groups))
        #expect(PairRules.canAdd(to: groups, except: groups[0].zoneName))
    }

    @Test func 相手のIDは招かれた側ではゾーンの持ち主() {
        #expect(pair(owner: "_aoi").partnerID(me: "me") == "_aoi")
        #expect(pair(partner: "_yuu").partnerID(me: "me") == "_yuu")
        // 自分が作ったグループでは、相手の Device が届くまで分からない。
        #expect(pair().partnerID(me: "me") == nil)
    }

    @Test func 同じ人とは2つ目のグループを作らない() {
        let invited = pair(owner: "_aoi")
        let created = pair(partner: "_yuu")
        let groups = [invited, created, pair(paired: false)]
        #expect(PairRules.isConnected(with: "_aoi", in: groups, me: "me", except: "couple.new"))
        #expect(PairRules.isConnected(with: "_yuu", in: groups, me: "me", except: "couple.new"))
        #expect(!PairRules.isConnected(with: "_mio", in: groups, me: "me", except: "couple.new"))
        // 参加済みのリンクをもう一度開いたときは、そのグループ自身を「もうつながっている」と数えない。
        #expect(!PairRules.isConnected(with: "_aoi", in: groups, me: "me", except: invited.zoneName))
    }

    @Test func まだ相手が来ていない招待はつながりに数えない() {
        // あおいに招かれたが、まだ参加し終えていないグループ（取りに行った直後）。
        let pending = pair(owner: "_aoi", paired: false)
        #expect(!PairRules.isConnected(with: "_aoi", in: [pending], me: "me", except: "couple.new"))
    }

    // MARK: ウィジェット（要件 F-3）

    @Test func 相手が何人いても届いたうちいちばん新しい1枚を出す() {
        let aoi = pair(owner: "_aoi")
        let yuu = pair(partner: "_yuu")
        let fromAoi = doodle(group: aoi.id, fromID: "_aoi", at: 100)
        let fromYuu = doodle(group: yuu.id, fromID: "_yuu", at: 200)
        let mineToAoi = doodle(group: aoi.id, fromID: "me", at: 300)
        #expect(WidgetFeed.pick(from: [fromAoi, fromYuu, mineToAoi], groups: [aoi, yuu], me: "me")?.id == fromYuu.id)
        // 後からあおいの一枚が届けば、そちらに替わる。
        let newer = doodle(group: aoi.id, fromID: "_aoi", at: 400)
        #expect(WidgetFeed.pick(from: [fromAoi, fromYuu, mineToAoi, newer], groups: [aoi, yuu], me: "me")?.id == newer.id)
    }

    @Test func 解除した相手の一枚は出さず_ほかの相手の一枚は残る() {
        let aoi = pair(owner: "_aoi")
        let yuu = pair(partner: "_yuu")
        let fromAoi = doodle(group: aoi.id, fromID: "_aoi", at: 100)
        let fromYuu = doodle(group: yuu.id, fromID: "_yuu", at: 200)
        // ゆうを解除した後（グループの一覧から消えた）。
        #expect(WidgetFeed.pick(from: [fromAoi, fromYuu], groups: [aoi], me: "me")?.id == fromAoi.id)
    }

    // MARK: 知らせ（要件 T-18）

    @Test func 解除の知らせは誰が解除したかを書く() {
        #expect(SendFailure.leftNotice(partner: "あおい") == "あおいが解除しました。")
        #expect(SendFailure.leftNotice(partner: nil) == "相手が解除しました。")
        #expect(SendFailure.leftNotice(partner: "  ") == "相手が解除しました。")
        #expect(SendFailure.zoneGoneNotice(isOwner: false, partner: "ゆう") == "ゆうが解除しました。")
        // 自分が作ったゾーンが消えたのは自分が消したときなので、出さない。
        #expect(SendFailure.zoneGoneNotice(isOwner: true, partner: "ゆう") == nil)
    }

    @Test func 続けて届いた知らせは両方残す() {
        #expect(SendFailure.appending("あおいが解除しました。", to: nil) == "あおいが解除しました。")
        let both = SendFailure.appending("ゆうが解除しました。", to: "あおいが解除しました。")
        #expect(both == "あおいが解除しました。\nゆうが解除しました。")
        // 同じ知らせは重ねない。
        #expect(SendFailure.appending("ゆうが解除しました。", to: both) == both)
    }

    // MARK: 画面に出す言葉

    @Test func 設定に出す相手のまとめ() {
        #expect(AppModel.partnerSummary(names: [], waiting: false) == "")
        #expect(AppModel.partnerSummary(names: [], waiting: true) == "待っています")
        #expect(AppModel.partnerSummary(names: ["あおい"], waiting: false) == "あおい")
        // 相手がいれば、招待を待っていても相手のほうを出す。
        #expect(AppModel.partnerSummary(names: ["あおい"], waiting: true) == "あおい")
        #expect(AppModel.partnerSummary(names: ["あおい", "ゆう", "みお"], waiting: false) == "3人")
    }

    @Test func 二人のグループの呼び名はふたり() {
        #expect(GroupKind.couple.label == "ふたり")
        #expect(GroupKind.couple.maxMembers == 2)
    }

    @Test func 上限と重複の理由は画面に出せる言葉() {
        #expect(CloudSyncError.tooManyPartners.localizedDescription.contains("\(PairRules.maxPairs) 人まで"))
        #expect(CloudSyncError.alreadyConnected.localizedDescription == "この相手とは、もうつながっています。")
    }
}
