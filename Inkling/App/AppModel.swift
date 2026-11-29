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
    /// 宛先のグループ。ひとり使いは DoodleGroup.solo.id。
    var selectedGroupID: UUID {
        didSet { UserDefaults.standard.set(selectedGroupID.uuidString, forKey: Self.selectedKey) }
    }
    /// 相手の画面に出る自分の名前。打つたびに iCloud に書かないように、渡すのは画面を閉じたとき（pushProfile）。
    var displayName: String {
        didSet { UserDefaults.standard.set(displayName, forKey: Self.nameKey) }
    }

    private static let selectedKey = "selectedGroupID"
    private static let nameKey = "displayName"

    init() {
        selectedGroupID = UserDefaults.standard.string(forKey: Self.selectedKey).flatMap(UUID.init(uuidString:)) ?? DoodleGroup.solo.id
        displayName = UserDefaults.standard.string(forKey: Self.nameKey) ?? ""
        groups = GroupStore.standard?.load() ?? []
    }

    /// カップルのグループ（最初の版は1つだけ。要件 P-3）。
    var couple: CloudGroup? { groups.first { $0.kind == .couple } }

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
    /// ひとり使いは自分のウィジェット。ふたりは相手の Device から。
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
        notice = snapshot.notice ?? snapshot.lastError
        if cloudGroup(id: selectedGroupID)?.isPaired != true {
            // 相手が初めて参加したら、宛先をふたりに切り替える。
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

    /// 名前と、自分のウィジェットの寸法を相手に渡す（要件 T-30）。
    func pushProfile() {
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
        return CloudProfile(name: displayName.trimmingCharacters(in: .whitespacesAndNewlines), widgetSizes: sizes)
    }

    func refreshWidget() {
        WidgetFeed.refresh(groups: groups, me: me)
    }
}
