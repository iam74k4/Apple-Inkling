import SwiftUI

/// 下に浮く道具の帯。上の段に色、下の段に道具（太さ・消しゴム・文字）と送るボタン。
/// 文字は出さず、記号で見せる（名前は VoiceOver と長押しの拡大表示で読める）。
/// ガラスは操作の層にだけ使い、紙（中身）には使わない。
/// どのボタンも押せる大きさは 44pt 四方。帯は大きな文字でも崩れない大きさで止め、
/// それより大きな文字の設定では、長押しで大きく見せる（Large Content Viewer）。
struct InkToolbar: View {
    @Bindable var model: CanvasModel
    var onText: () -> Void
    var onPost: () -> Void
    /// 時刻を決めて送る道（要件 F-21）。ふたりのときだけ。送るボタンの左の時計と、送るボタンの長押しから選べる。
    var schedule: Schedule?

    /// 時刻を決めて送る道。
    struct Schedule {
        /// 「朝に届ける」の時刻（相手が決めた朝の時刻を、相手の土地で数えたもの）。
        var morning: Date
        /// 相手の端末のタイムゾーン（この端末と違うときだけ）。朝の時刻を相手の時刻で書く。
        var partnerTimeZone: TimeZone?
        var onMorning: () -> Void
        var onPickTime: () -> Void
    }

    private static let target: CGFloat = 44

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 10) {
                HStack(spacing: 0) {
                    ForEach(InkColor.allCases) { ink in
                        colorButton(ink)
                    }
                }
                .padding(.horizontal, 10)
                .glassEffect(.regular.interactive(), in: .capsule)

                HStack(spacing: 12) {
                    HStack(spacing: 0) {
                        widthButton
                        eraserButton
                        textButton
                    }
                    .padding(.horizontal, 8)
                    .glassEffect(.regular.interactive(), in: .capsule)

                    if let schedule {
                        scheduleButton(schedule)
                    }
                    sendButton
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// 送る。描く前は色を付けずガラスだけ（重く見えないように）、描いたら藍の地にする。
    /// 藍の地の上の記号は OnAccent（明るい表示は白、暗い表示は墨。暗い表示の薄い藍に白では見えにくいため）。
    @ViewBuilder
    private var sendButton: some View {
        let button = Button(action: onPost) {
            Image(systemName: "paperplane.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(model.hasContent ? Color("OnAccent") : Color(uiColor: .tertiaryLabel))
                .frame(width: 36, height: 36)
        }
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .disabled(!model.hasContent)
        .accessibilityLabel("送る")
        .accessibilityShowsLargeContentViewer {
            Label("送る", systemImage: "paperplane.fill")
        }
        if model.hasContent {
            let prominent = button
                .buttonStyle(.glassProminent)
                .tint(Color("AccentColor"))
            if let schedule {
                // 押すとすぐ送る。長押しで、届ける時刻を選べる（要件 F-21）。
                prominent
                    .contextMenu { scheduleMenu(schedule) }
                    .accessibilityHint("長押しで、届ける時刻を選べます")
                    .accessibilityAction(named: "朝に届ける", schedule.onMorning)
                    .accessibilityAction(named: "時刻を決めて送る", schedule.onPickTime)
            } else {
                prominent
            }
        } else {
            button.buttonStyle(.glass)
        }
    }

    /// 届ける時刻を選ぶ時計のボタン（要件 F-21）。長押しを知らなくても見つけられるように、送るボタンの隣に置く。
    private func scheduleButton(_ schedule: Schedule) -> some View {
        Menu {
            scheduleMenu(schedule)
        } label: {
            Image(systemName: "clock")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(model.hasContent ? Color(uiColor: .label) : Color(uiColor: .tertiaryLabel))
                .frame(width: 30, height: 30)
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .disabled(!model.hasContent)
        .accessibilityLabel("届ける時刻を選ぶ")
        .accessibilityShowsLargeContentViewer {
            Label("届ける時刻を選ぶ", systemImage: "clock")
        }
    }

    @ViewBuilder
    private func scheduleMenu(_ schedule: Schedule) -> some View {
        Button(action: schedule.onMorning) {
            Text("朝に届ける")
            Text(Self.morningText(schedule))
            Image(systemName: "sunrise")
        }
        Button("時刻を決める", systemImage: "clock", action: schedule.onPickTime)
    }

    /// 「朝に届ける」の時刻。相手の土地の時刻が違うときは、相手の時刻で書く（相手が決めた朝の時刻のまま見えるように）。
    static func morningText(_ schedule: Schedule, now: Date = .now) -> String {
        guard let zone = schedule.partnerTimeZone else {
            return NoteTime.upcoming(schedule.morning, relativeTo: now)
        }
        var calendar = Calendar.current
        calendar.timeZone = zone
        return "相手の時刻で \(NoteTime.upcoming(schedule.morning, relativeTo: now, calendar: calendar))"
    }

    private func colorButton(_ ink: InkColor) -> some View {
        let selected = !model.erasing && model.color == ink
        return Button {
            model.select(ink)
        } label: {
            Circle()
                .fill(Color(uiColor: ink.swatchColor))
                .frame(width: 26, height: 26)
                .padding(3)
                .overlay {
                    Circle().strokeBorder(.primary.opacity(selected ? 0.85 : 0), lineWidth: 2)
                }
                .frame(width: Self.target, height: Self.target)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("インク：\(ink.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            Label(ink.name, systemImage: "circle.fill")
        }
    }

    /// 太さは押すたびに 細 → 中 → 太 と変わる。いまの段は、丸の大きさで見せる。
    private var widthButton: some View {
        Button(action: model.cycleWidth) {
            Circle()
                .fill(Color(uiColor: .label))
                .frame(width: model.width.points + 3, height: model.width.points + 3)
                .frame(width: Self.target, height: Self.target)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("太さ")
        .accessibilityValue(model.width.label)
        .accessibilityHint("押すと、細・中・太の順に変わります")
        .accessibilityShowsLargeContentViewer {
            Label("太さ：\(model.width.label)", systemImage: "circle.fill")
        }
    }

    private var eraserButton: some View {
        Button {
            model.erasing.toggle()
        } label: {
            Image(systemName: model.erasing ? "eraser.fill" : "eraser")
                .font(.system(size: 20))
                .foregroundStyle(model.erasing ? Color("AccentColor") : Color(uiColor: .label))
                .frame(width: Self.target, height: Self.target)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("消しゴム")
        .accessibilityAddTraits(model.erasing ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            Label("消しゴム", systemImage: "eraser")
        }
    }

    /// 文字を打って紙に置く（要件 F-15）。
    private var textButton: some View {
        Button(action: onText) {
            Image(systemName: "textformat")
                .font(.system(size: 20))
                .foregroundStyle(Color(uiColor: .label))
                .frame(width: Self.target, height: Self.target)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!model.canAddText)
        .accessibilityLabel("文字を置く")
        .accessibilityShowsLargeContentViewer {
            Label("文字を置く", systemImage: "textformat")
        }
    }
}
