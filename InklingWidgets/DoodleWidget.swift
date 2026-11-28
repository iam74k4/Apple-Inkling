import PencilKit
import SwiftUI
import WidgetKit

/// 相手の一枚を出すウィジェット（要件 D-3・D-4・F-3）。
/// App Group の最新の一枚を読み、置かれた大きさと表示に合わせて、要る1枚だけをその場で絵にする（要件 T-10・T-11）。
struct DoodleWidget: Widget {
    static let kind = "InklingDoodle"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: DoodleProvider()) { entry in
            DoodleWidgetView(entry: entry)
        }
        .configurationDisplayName("相手の一枚")
        .description("届いた最新の一枚を出します。")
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

    static func empty(at date: Date = .now) -> DoodleEntry {
        DoodleEntry(date: date, doodle: nil, target: .zero, hideWhenLocked: false)
    }
}

struct DoodleProvider: TimelineProvider {
    func placeholder(in context: Context) -> DoodleEntry { .empty() }

    func getSnapshot(in context: Context, completion: @escaping (DoodleEntry) -> Void) {
        completion(makeEntry(at: .now, in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DoodleEntry>) -> Void) {
        recordSize(in: context)
        let now = Date.now
        // 日付の変わり目にも描き直す（「23:05」を「昨日 23:05」に変えるため。要件 T-12）。
        let entries = [makeEntry(at: now, in: context), makeEntry(at: NoteTime.nextMidnight(after: now), in: context)]
        // 予備として1時間ごとに更新を頼む。ふだんはアプリの投函とプッシュで描き直す。
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(60 * 60))))
    }

    private func makeEntry(at date: Date, in context: Context) -> DoodleEntry {
        guard let stored = SharedStore.loadLatest() else { return .empty(at: date) }
        let target = WidgetLayout.contentSize(for: context.displaySize, accessory: context.family == .accessoryRectangular)
        return DoodleEntry(date: date, doodle: stored, target: target, hideWhenLocked: SharedStore.settings().hideWhenLocked)
    }

    /// 置かれた大きさの「絵が入る枠」の寸法を書いておく。紙の形をそれに合わせる（要件 D-2・T-30）。
    private func recordSize(in context: Context) {
        let shape: PaperShape? = switch context.family {
        case .systemSmall: .small
        case .systemMedium: .medium
        case .systemLarge: .large
        default: nil
        }
        if let shape {
            SharedStore.recordWidgetSize(WidgetLayout.contentSize(for: context.displaySize, accessory: false), for: shape)
        }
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
            .widgetURL(URL(string: "inkling://latest"))
            .containerBackground(for: .widget) {
                Color(uiColor: Palette.paper)
            }
    }

    @ViewBuilder
    private var content: some View {
        if let doodle = entry.doodle {
            let image = render(doodle)
            let label = doodle.meta.accessibilityText(relativeTo: entry.date)
            if family == .accessoryRectangular {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(WidgetLayout.accessoryInset)
                    .privacySensitive(entry.hideWhenLocked)
                    .accessibilityLabel(label)
            } else {
                // 絵の枠と添え書きの高さは WidgetLayout と同じにする（アプリの紙の形がこの枠に合うように）。
                VStack(spacing: 0) {
                    Image(uiImage: image)
                        .resizable()
                        .widgetAccentedRenderingMode(.accented)
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .privacySensitive(entry.hideWhenLocked)
                    HStack {
                        Text("\(doodle.meta.from) ・ \(NoteTime.string(for: doodle.meta.sentAt, relativeTo: entry.date))")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color(uiColor: Palette.note))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(height: WidgetLayout.footer, alignment: .bottom)
                }
                .padding(WidgetLayout.inset)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
            }
        } else {
            emptyState
        }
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

    private var emptyState: some View {
        VStack(spacing: 4) {
            Image(systemName: "scribble")
                .font(family == .accessoryRectangular ? .body : .title2)
            if family != .accessoryRectangular {
                Text("まだ届いていません")
                    .font(.caption.weight(.medium))
                Text("アプリで最初の一枚を描いてみましょう")
                    .font(.caption2)
                    .multilineTextAlignment(.center)
            }
        }
        .foregroundStyle(Color(uiColor: Palette.note))
        .padding(12)
    }
}
