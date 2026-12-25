import Foundation
import Observation
import WidgetKit

/// アプリ全体の状態。iCloud の状態・グループ・いまの宛先・自分の名前（要件 G-1・G-5）。
@MainActor
@Observable
final class AppModel {
    private(set) var status: CloudStatus = .checking
    private(set) var me: String?
    private(set) var groups: [CloudGroup] = []
    /// 一度だけ出す知らせ（相手が解除した、参加できなかった、など）。
    private(set) var notice: String?
    /// この端末に、いま置かれているウィジェットの置き場所。まだ聞いていなければ nil。
    private(set) var placedWidgets: Set<WidgetPlacement>?
    /// ふたりの一枚への返事（要件 F-5）。送っている途中の自分の操作を重ねたもの。
    private(set) var reactions: [StoredReaction] = []
    /// 押したが、まだ写しに入っていない自分のスタンプ（記録の名前 → 付けたか）。読み直しても一瞬戻らないように重ねる。
    @ObservationIgnored private var pendingReactions: [String: PendingReaction] = [:]
    /// スタンプの操作は、押した順に1つずつ送る（続けて押したときに、後の操作が先に入らないように）。
    @ObservationIgnored private var reactionQueue: Task<Void, Never>?

    private struct PendingReaction {
        var reaction: StoredReaction
        var on: Bool
        var token: UUID
    }
    /// 宛先のグループ。ひとり使いは DoodleGroup.solo.id。
    var selectedGroupID: UUID {
        didSet { UserDefaults.standard.set(selectedGroupID.uuidString, forKey: Self.selectedKey) }
    }
    /// 相手の画面に出る自分の名前。打つたびに iCloud に書かないように、渡すのは画面を閉じたとき（pushProfile）。
    var displayName: String {
        didSet { UserDefaults.standard.set(displayName, forKey: Self.nameKey) }
    }
    /// 相手が「朝に届ける」と選んだときに届く、この端末の朝の時刻（0 時からの分。要件 F-21）。既定は 7:00。
    var morningMinutes: Int {
        didSet { UserDefaults.standard.set(morningMinutes, forKey: Self.morningKey) }
    }

    /// 相手の一枚が届いたら通知する（要件 F-4）。既定はオン。切ると、中継は通知を出さずにウィジェットだけを変える。
    var notificationsOn: Bool {
        didSet {
            UserDefaults.standard.set(notificationsOn, forKey: NotificationPermission.isOnKey)
            Task { await NotificationPermission.refreshAlerts() }
        }
    }
    /// 通知の許可を、このアプリを開いている間にもう聞いたか。
    @ObservationIgnored private var askedNotifications = false

    /// もう出さない、初めての人への案内（要件 F-22）。
    private(set) var seenGuides: Set<GuideStep> = FirstRunGuide.loadSeen()

    private static let selectedKey = "selectedGroupID"
    private static let nameKey = "displayName"
    private static let morningKey = "morningMinutes"

    init() {
        let defaults = UserDefaults.standard
        selectedGroupID = defaults.string(forKey: Self.selectedKey).flatMap(UUID.init(uuidString:)) ?? DoodleGroup.solo.id
        displayName = defaults.string(forKey: Self.nameKey) ?? ""
        morningMinutes = defaults.object(forKey: Self.morningKey) as? Int ?? NoteTime.defaultMorningMinutes
        notificationsOn = NotificationPermission.isOn
        groups = GroupStore.standard?.load() ?? []
        reactions = ReactionStore.standard?.all() ?? []
    }

    /// 写しの返事に、送っている途中の自分の操作を重ねる。
    private func withPending(_ stored: [StoredReaction]) -> [StoredReaction] {
        var items = stored.filter { pendingReactions[$0.id] == nil }
        items += pendingReactions.values.filter(\.on).map(\.reaction)
        return items
    }

    /// つながっている相手（相手ごとに、2人のグループが1つ。要件 F-1）。作った順。
    var partners: [CloudGroup] { groups.filter(\.isPaired) }

    /// 相手が1人でもいるか。
    var hasPartner: Bool { groups.contains(where: \.isPaired) }

    /// 自分が作って、まだ相手が来ていない招待。待っている招待は一度に1つ。
    var waitingInvite: CloudGroup? { groups.first { $0.isOwner && !$0.isPaired } }

    /// 相手をもう1人足せるか（上限。要件 F-1）。
    var canAddPartner: Bool { PairRules.canAdd(to: groups) }

    /// 設定に出す、相手のまとめ。1人なら名前、2人からは人数、招待だけなら「待っています」。
    var partnerSummary: String {
        Self.partnerSummary(names: partners.map { $0.partner(me: me)?.name ?? "相手" }, waiting: waitingInvite != nil)
    }

    nonisolated static func partnerSummary(names: [String], waiting: Bool) -> String {
        switch names.count {
        case 0: waiting ? "待っています" : ""
        case 1: names[0]
        default: "\(names.count)人"
        }
    }

    /// いまの宛先。グループが消えていたら、ひとり使いに戻す。
    var currentGroup: DoodleGroup {
        cloudGroup(id: selectedGroupID).map { $0.doodleGroup(me: me) } ?? .solo
    }

    var currentCloudGroup: CloudGroup? { cloudGroup(id: selectedGroupID) }

    /// 宛先に選べるグループ。相手が参加したグループだけ。
    var destinations: [DoodleGroup] {
        [.solo] + groups.filter(\.isPaired).map { $0.doodleGroup(me: me) }
    }

    func cloudGroup(id: UUID?) -> CloudGroup? {
        guard let id else { return nil }
        return groups.first { $0.id == id }
    }

    /// 宛先の人がいま置いているウィジェットの寸法（紙の形と見え方の見本を合わせる。要件 D-2）。
    /// ひとり使いは自分のウィジェット。ふたりは、いまの宛先の相手の Device から（宛先を切り替えたら、その相手のもの）。
    var recipientWidgetSizes: [WidgetPlacement: WidgetSizeRecord] {
        currentCloudGroup?.partnerWidgetSizes(me: me) ?? ownWidgetSizes
    }

    /// 自分のウィジェットの寸法のうち、いま置かれているものだけ（外したウィジェットの寸法は残っているため）。
    var ownWidgetSizes: [WidgetPlacement: WidgetSizeRecord] {
        let measured = SharedStore.widgetSizes()
        guard let placedWidgets else { return measured }
        return measured.filter { placedWidgets.contains($0.key) }
    }

    /// いま置かれているウィジェットを WidgetCenter に聞く。アプリが前に出るたびに呼ぶ。
    func refreshPlacedWidgets() async {
        guard let infos = try? await WidgetCenter.shared.currentConfigurations() else { return }
        placedWidgets = Set(infos
            .filter { $0.kind == WidgetPlacement.doodleWidgetKind }
            .compactMap { WidgetPlacement(family: $0.family) })
    }

    func reload() async {
        let snapshot = await CloudSync.shared.snapshot()
        let wasPaired = Set(groups.filter(\.isPaired).map(\.id))
        status = snapshot.status
        me = snapshot.me
        groups = snapshot.groups
        reactions = withPending(ReactionStore.standard?.all() ?? [])
        // 知らせと、うまくいかなかった理由の両方があれば、両方を出す（片方だけ出して、もう片方を消さないように）。
        let messages = [snapshot.notice, snapshot.lastError].compactMap { $0 }
        notice = messages.isEmpty ? nil : messages.joined(separator: "\n")
        // 相手とつながったら、通知を出してよいかを一度だけ聞く（要件 F-4。まだ聞いていなければ）。
        if !askedNotifications, groups.contains(where: \.isPaired), !AppEnvironment.isRunningTests {
            askedNotifications = true
            Task { await NotificationPermission.requestIfNeeded() }
        }
        if cloudGroup(id: selectedGroupID)?.isPaired != true {
            // 宛先が「自分」のときに相手が参加したら、宛先をその相手に切り替える。
            // ほかの相手に描いている途中なら、宛先は変えない（相手は宛先のメニューに増える）。
            if let newlyPaired = groups.first(where: { $0.isPaired && !wasPaired.contains($0.id) }) {
                selectedGroupID = newlyPaired.id
            } else if selectedGroupID != DoodleGroup.solo.id {
                selectedGroupID = DoodleGroup.solo.id
            }
        }
    }

    func clearNotice() {
        notice = nil
        Task { await CloudSync.shared.clearNotice() }
    }

    // MARK: 名前

    /// 前に相手へ渡した自分の名前（自分の Device の記録から分かったもの）。
    var knownName: String? {
        guard let me else { return nil }
        return groups
            .flatMap(\.members)
            .filter { $0.id == me && !$0.name.isEmpty }
            .max { $0.updatedAt < $1.updatedAt }?
            .name
    }

    /// ふたりの一枚に載せる送り主の名前。空にしていたら、前に相手へ渡した名前を使う
    /// （相手の画面に「自分」と出ないように）。
    var senderName: String {
        Self.senderName(typed: displayName, known: knownName)
    }

    nonisolated static func senderName(typed: String, known: String?) -> String {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return known ?? ""
    }

    /// ふたりで使っている間は、名前を空にできない（相手の画面に名前が出なくなるため）。
    /// 空のまま画面を閉じたら、前に相手へ渡した名前に戻す。
    private func restoreNameIfEmpty() {
        guard displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              groups.contains(where: \.isPaired),
              let knownName
        else { return }
        displayName = knownName
    }

    /// 名前と、自分のウィジェットの寸法を相手に渡す（要件 T-30）。
    func pushProfile() {
        restoreNameIfEmpty()
        let profile = makeProfile()
        Task { await CloudSync.shared.updateProfile(profile) }
    }

    /// 渡し終えるまで待つ版（招待を作る・参加する前に使う）。
    func syncProfile() async {
        await CloudSync.shared.updateProfile(makeProfile())
    }

    private func makeProfile() -> CloudProfile {
        var sizes: [String: WidgetSizeRecord] = [:]
        for (placement, size) in ownWidgetSizes { sizes[placement.rawValue] = size }
        return CloudProfile(
            name: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            widgetSizes: sizes,
            morningMinutes: morningMinutes,
            timeZone: TimeZone.current.identifier
        )
    }

    // MARK: 返事（要件 F-5）

    /// 相手とつながっているグループの一枚か（返事を付けられる・見られる一枚）。
    func isShared(_ doodle: StoredDoodle) -> Bool {
        cloudGroup(id: doodle.meta.groupID)?.isPaired == true
    }

    /// 自分がその一枚に付けているスタンプ。
    func myReactions(to doodle: StoredDoodle) -> Set<ReactionKind> {
        guard let me else { return [] }
        return Set(reactions.filter { $0.doodleID == doodle.id && $0.fromID == me }.map(\.kind))
    }

    /// 相手がその一枚に付けたスタンプ（付けた順）。
    func partnerReactions(to doodle: StoredDoodle) -> [ReactionKind] {
        guard let me else { return [] }
        return reactions
            .filter { $0.doodleID == doodle.id && $0.fromID != me }
            .sorted { $0.createdAt < $1.createdAt }
            .map(\.kind)
    }

    /// スタンプを付ける・外す。画面は待たずに変え、iCloud には後ろで送る。
    func toggleReaction(_ kind: ReactionKind, on doodle: StoredDoodle) {
        guard let me, let groupID = doodle.meta.groupID, isShared(doodle) else { return }
        let on = !myReactions(to: doodle).contains(kind)
        let reaction = StoredReaction(doodleID: doodle.id, kind: kind, fromID: me, groupID: groupID, createdAt: .now)
        let token = UUID()
        pendingReactions[reaction.id] = PendingReaction(reaction: reaction, on: on, token: token)
        reactions.removeAll { $0.id == reaction.id }
        if on { reactions.append(reaction) }
        let previous = reactionQueue
        reactionQueue = Task {
            await previous?.value
            await CloudSync.shared.setReaction(kind, on: doodle, to: on)
            // 写しに入ったので、重ねるのをやめる（その後にまた押していれば、そちらを残す）。
            if pendingReactions[reaction.id]?.token == token { pendingReactions[reaction.id] = nil }
            reactions = withPending(ReactionStore.standard?.all() ?? [])
        }
    }

    /// 相手の名前（その一枚のグループの、自分でないメンバー）。
    func partnerName(for doodle: StoredDoodle) -> String {
        cloudGroup(id: doodle.meta.groupID)?.partner(me: me)?.name ?? "相手"
    }

    /// 相手に「朝に届ける」ときの時刻（要件 F-21）。
    func partnerMorning(after now: Date = .now) -> Date? {
        guard let group = currentCloudGroup, group.isPaired else { return nil }
        return group.partnerMorning(me: me, after: now)
    }

    /// 相手の端末のタイムゾーン。この端末と同じ、またはまだ分からなければ nil（相手の時刻を書き添えるかを決める）。
    func partnerTimeZone(at date: Date = .now) -> TimeZone? {
        guard let identifier = currentCloudGroup?.partner(me: me)?.timeZone,
              let zone = TimeZone(identifier: identifier),
              zone.secondsFromGMT(for: date) != TimeZone.current.secondsFromGMT(for: date)
        else { return nil }
        return zone
    }

    func refreshWidget() {
        WidgetFeed.refresh(groups: groups, me: me)
    }

    // MARK: 初めての人への案内（要件 F-22）

    /// いま描く画面に出す案内。
    var pendingGuides: [GuideStep] {
        FirstRunGuide.pending(
            widgetPlaced: placedWidgets.map { !$0.isEmpty },
            paired: hasPartner,
            seen: seenGuides
        )
    }

    /// 案内を済んだことにして、もう出さない。
    func markGuideSeen(_ step: GuideStep) {
        guard seenGuides.insert(step).inserted else { return }
        FirstRunGuide.saveSeen(seenGuides)
    }
}
