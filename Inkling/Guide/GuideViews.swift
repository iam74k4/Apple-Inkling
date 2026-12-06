import SwiftUI

/// 描く画面の上に出す、初めての人への案内（要件 F-22）。短い言葉の付いた小さなボタンを横に並べる。
/// 済んだものは出さないので、ふだんは何も出ない。
struct GuideChips: View {
    let steps: [GuideStep]
    var onTap: (GuideStep) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(steps) { step in
                Button {
                    onTap(step)
                } label: {
                    Label(step.title, systemImage: step.symbol)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .accessibilityHint(step.hint)
            }
            Spacer(minLength: 0)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// 案内の中身をシートで出す。
struct GuideSheet: View {
    let step: GuideStep
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GuideContent(step: step)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("閉じる", systemImage: "xmark") { dismiss() }
                    }
                }
        }
    }
}

/// 案内の中身。描く画面からはシートで、設定からは一覧の先で出す。
struct GuideContent: View {
    let step: GuideStep

    private struct Line: Identifiable {
        let symbol: String
        let text: String
        var id: String { text }
    }

    var body: some View {
        Form {
            Section {
                ForEach(lines) { line in
                    Label {
                        Text(line.text)
                    } icon: {
                        Image(systemName: line.symbol)
                            .foregroundStyle(Color("AccentColor"))
                    }
                }
            } footer: {
                Text(note)
            }
        }
        .navigationTitle(step.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var lines: [Line] {
        switch step {
        case .widget:
            // 「編集」の置き場所は iOS の版で変わるので、「上のボタン」と書く。
            [
                Line(symbol: "1.circle.fill", text: "ホーム画面の何もない所を長押しします。"),
                Line(symbol: "2.circle.fill", text: "上のボタンから「ウィジェットを追加」を選びます。"),
                Line(symbol: "3.circle.fill", text: "「Inkling」を選んで置きます。"),
            ]
        case .morning:
            [
                Line(symbol: "clock", text: "送るボタンの隣の時計を押して、「朝に届ける」を選びます。"),
                Line(symbol: "sunrise", text: "相手の朝の時刻に届きます。それまで相手には見えません。"),
                Line(symbol: "arrow.uturn.backward", text: "届く前なら、上に並ぶ絵を長押しして取り消せます。"),
            ]
        case .invite:
            []
        }
    }

    private var note: String {
        switch step {
        case .widget: "送った絵と届いた絵が、ウィジェットに出ます。ロック画面にも置けます。"
        case .morning: "朝の時刻は、受け取る人が設定で決めます（はじめは 7:00）。"
        case .invite: ""
        }
    }
}

#Preview {
    GuideSheet(step: .widget)
}
