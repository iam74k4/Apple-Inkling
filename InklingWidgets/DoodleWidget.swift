import PencilKit
import SwiftUI
import WidgetKit

/// 相手の一枚を出すウィジェット（要件 D-3・D-4・F-3）。
/// App Group の最新の一枚を読み、置かれた大きさと表示に合わせて、要る1枚だけをその場で絵にする（要件 T-10・T-11）。
/// ホーム画面と StandBy では、相手の一枚に ♡ のボタンを1つ置く（要件 F-5・T-13）。
struct DoodleWidget: Widget {
    static let kind = WidgetPlacement.doodleWidgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: DoodleProvider()) { entry in
            DoodleWidgetView(entry: entry)
        }
        .configurationDisplayName("届いた絵")
        .description("届いた最新の絵を表示します。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
        .contentMarginsDisabled()
        .pushHandler(DoodlePushHandler.self)
    }
}

/// ウィジェットのプッシュのトークンを受け取る（試し打ち M1）。M2 からは iCloud の共有の Device に書く（要件 T-3）。
struct DoodlePushHandler: WidgetPushHandler {
    func pushTokenDidChange(_ pushInfo: WidgetPushInfo, widgets: [WidgetInfo]) {
        let token = pushInfo.token.map { String(format: "%02x", $0) }.joined()
        let families = widgets.map { String(describing: $0.family) }
        SharedStore.saveWidgetToken(WidgetTokenRecord(token: token, families: families, updatedAt: .now))
    }
}

struct DoodleEntry: TimelineEntry {
    let date: Date
    let doodle: StoredDoodle?
    /// 絵を収める大きさ（ウィジェットの寸法から余白と添え書きを除いたもの）。
    let target: CGSize
    let hideWhenLocked: Bool
    /// ♡ のボタンを出すか（相手とつながっているグループの、相手の一枚のとき）。
    var canHeart = false
    /// 自分の一枚か（ひとり使い。VoiceOver で「自分の絵」と読む）。
    var mine = true
    /// もう ♡ を付けているか。
    var hearted = false

    static func empty(at date: Date = .now) -> DoodleEntry {
        DoodleEntry(date: date, doodle: nil, target: .zero, hideWhenLocked: false)
    }
}

struct DoodleProvider: TimelineProvider {
    func placeholder(in context: Context) -> DoodleEntry { .empty() }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (DoodleEntry) -> Void) {
        let target = Self.target(in: context)
        Task {
            let now = Date.now
            completion(Self.makeEntry(await Self.current(at: now), at: now, target: target))
        }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<DoodleEntry>) -> Void) {
        recordSize(in: context)
        let target = Self.target(in: context)
        Task {
            let now = Date.now
            let doodle = await Self.current(at: now)
            // 日付の変わり目にも描き直す（「23:05」を「昨日 23:05」に変えるため。要件 T-12）。
            let entries = [now, NoteTime.nextMidnight(after: now)].map { Self.makeEntry(doodle, at: $0, target: target) }
            // ふだんはアプリの送信とプッシュで描き直す。予備として1時間ごとと、まだ届いていない一枚の時刻に描き直しを頼む。
            let reload = WidgetChoice.nextReload(after: now, upcoming: SharedStore.loadUpcoming())
            completion(Timeline(entries: entries, policy: .after(reload)))
        }
    }

    /// いま出す一枚。時刻を決めて送られた一枚は、時刻が来たら iCloud にまだあるかを確かめてから出す（要件 F-21・T-38）。
    /// 送った人が取り消していたら、アプリが動くのを待たずに捨てる。
    private static func current(at now: Date) async -> StoredDoodle? {
        let latest = SharedStore.loadLatest()
        let upcoming = SharedStore.loadUpcoming()
        guard let upcoming, WidgetChoice.needsCheck(upcoming, at: now) else { return latest }
        let presence = await WidgetCloud.presence(of: upcoming, context: SharedStore.loadCloudContext())
        if SharedStore.loadUpcoming()?.id == upcoming.id {
            switch presence {
            case .gone:
                SharedStore.saveUpcoming(nil)
            case .present:
                // 届いたと確かめられた一枚は、最新の一枚にする（次に描き直すたびに iCloud へ確かめに行かないように）。
                // アプリが次に動いたときに、綴りから選び直して書き直す。
                try? SharedStore.saveLatest(upcoming)
                SharedStore.saveUpcoming(nil)
            case .unknown:
                break
            }
        }
        return WidgetChoice.doodle(latest: latest, upcoming: upcoming, presence: presence, at: now)
    }

    private static func target(in context: Context) -> CGSize {
        WidgetLayout.contentSize(for: context.displaySize, accessory: context.family == .accessoryRectangular)
    }

    private static func makeEntry(_ stored: StoredDoodle?, at date: Date, target: CGSize) -> DoodleEntry {
        guard let stored else { return .empty(at: date) }
        var entry = DoodleEntry(date: date, doodle: stored, target: target, hideWhenLocked: SharedStore.settings().hideWhenLocked)
        let cloud = SharedStore.loadCloudContext()
        entry.mine = stored.meta.isMine(me: cloud?.me)
        // ♡ は、相手とつながっているグループの、相手の一枚にだけ付けられる。
        if let cloud, let me = cloud.me, let groupID = stored.meta.groupID,
           cloud.zone(for: groupID) != nil, !stored.meta.isMine(me: me) {
            entry.canHeart = true
            let heart = StoredReaction(doodleID: stored.id, kind: .heart, fromID: me, groupID: groupID, createdAt: date)
            entry.hearted = ReactionStore.standard?.isOn(heart) ?? false
        }
        return entry
    }

    /// 置かれた大きさの「絵が入る枠」の寸法を書いておく。紙の形と、相手の見え方の見本をそれに合わせる（要件 D-2・T-30）。
    private func recordSize(in context: Context) {
        guard let placement = WidgetPlacement(family: context.family) else { return }
        SharedStore.recordWidgetSize(
            WidgetLayout.contentSize(for: context.displaySize, accessory: placement.isLockScreen),
            for: placement
        )
    }
}

struct DoodleWidgetView: View {
    let entry: DoodleEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        content
            // 押したら、ウィジェットに出ているその一枚を開く（アプリが選び直した別の一枚を開かないように）。
            .widgetURL(entry.doodle.flatMap { URL(string: "inkling://doodle/\($0.id.uuidString)") } ?? URL(string: "inkling://latest"))
            .containerBackground(for: .widget) {
                Color(uiColor: Palette.paper)
            }
    }

    @ViewBuilder
    private var content: some View {
        if let doodle = entry.doodle {
            let image = render(doodle)
            let label = doodle.meta.accessibilityText(relativeTo: entry.date, mine: entry.mine)
            if family == .accessoryRectangular {
                // ロック画面でも、誰からの絵かと時刻を下に1行で出す（要件 D-4）。
                // 「ロック中は隠す」では、絵と一緒に名前も隠す（誰とやりとりしているかを見せないように。要件 D-6）。
                VStack(spacing: 0) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Text(lockScreenNote(for: doodle))
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: WidgetLayout.accessoryFooter, alignment: .bottom)
                }
                .padding(WidgetLayout.accessoryInset)
                .privacySensitive(entry.hideWhenLocked)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
            } else {
                // 絵の枠と添え書きの高さは WidgetLayout と同じにする（アプリの紙の形がこの枠に合うように）。
                // VoiceOver では、絵と添え書きを1つにまとめて読み、♡ のボタンは別に読む。
                VStack(spacing: 0) {
                    Image(uiImage: image)
                        .resizable()
                        .widgetAccentedRenderingMode(.accented)
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .privacySensitive(entry.hideWhenLocked)
                        .accessibilityLabel(label)
                    Text("\(doodle.meta.from) ・ \(NoteTime.string(for: doodle.meta.arrivesAt, relativeTo: entry.date))")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(uiColor: Palette.note))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // ♡ と重ならないように、右を空けておく。
                        .padding(.trailing, entry.canHeart ? Self.heartWidth : 0)
                        .frame(height: WidgetLayout.footer, alignment: .bottom)
                        .accessibilityHidden(true)
                }
                .padding(WidgetLayout.inset)
                .overlay(alignment: .bottomTrailing) {
                    if entry.canHeart {
                        heartButton(for: doodle)
                    }
                }
                .accessibilityElement(children: .contain)
            }
        } else {
            emptyState
        }
    }

    /// ロック画面の添え書き。相手の絵は「あおい ・ 23:05」、自分へ送った絵は時刻だけ（「自分」と出しても意味が無いため）。
    private func lockScreenNote(for doodle: StoredDoodle) -> String {
        let time = NoteTime.string(for: doodle.meta.arrivesAt, relativeTo: entry.date)
        return entry.mine ? time : "\(doodle.meta.from) ・ \(time)"
    }

    /// ♡ の記号の幅と、押せる所の左の広がり。
    private static let heartWidth: CGFloat = 16
    private static let heartReach: CGFloat = 14

    /// ♡ のボタン。添え書きの段の右に置く。押せる所は、添え書きの段と、その下と右の余白に広げる。
    /// 絵の枠には重ねない（絵を押すと再生が開くので、押し間違えないように）。
    private func heartButton(for doodle: StoredDoodle) -> some View {
        Button(intent: HeartIntent(doodleID: doodle.id)) {
            Image(systemName: entry.hearted ? "heart.fill" : "heart")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(uiColor: InkColor.shu.swatchColor))
                .widgetAccentable()
                .frame(width: Self.heartWidth, height: WidgetLayout.footer, alignment: .bottomTrailing)
                .padding(.leading, Self.heartReach)
                .padding([.trailing, .bottom], WidgetLayout.inset)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("ハート")
        .accessibilityValue(entry.hearted ? "送りました" : "")
        .accessibilityHint(entry.hearted ? "押すと、外します" : "押すと、相手に届きます")
    }

    /// 白一色の場所（ロック画面・着色したホーム画面）では白い絵、ふだんは明暗に合わせた絵。要る1枚だけを作る。
    private func render(_ doodle: StoredDoodle) -> UIImage {
        let style: DrawingRenderer.Style =
            if family == .accessoryRectangular || renderingMode != .fullColor { .mono }
            else if colorScheme == .dark { .dark }
            else { .light }
        return DrawingRenderer.image(
            of: doodle.drawing,
            texts: doodle.meta.texts,
            canvasSize: doodle.meta.canvasSize,
            fitting: entry.target,
            displayScale: displayScale,
            style: style
        )
    }

    /// まだ絵が無いときは、記号だけを出す（文字は VoiceOver で読む）。
    private var emptyState: some View {
        VStack(spacing: 4) {
            Image(systemName: "scribble")
                .font(family == .accessoryRectangular ? .body : .title2)
                .accessibilityLabel("まだ絵がありません")
        }
        .foregroundStyle(Color(uiColor: Palette.note))
        .padding(12)
    }
}
