import SwiftUI

/// 下に浮く道具の帯。上の段に色、下の段に道具（太さ・消しゴム・文字）と投函。
/// ガラスは操作の層にだけ使い、紙（中身）には使わない。
/// どのボタンも押せる大きさは 44pt 四方。帯は大きな文字でも崩れない大きさで止め、
/// それより大きな文字の設定では、長押しで大きく見せる（Large Content Viewer）。
struct InkToolbar: View {
    @Bindable var model: CanvasModel
    var onText: () -> Void
    var onPost: () -> Void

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

                    Button(action: onPost) {
                        Label("投函", systemImage: "paperplane.fill")
                            .font(.headline)
                            .frame(minWidth: 96, minHeight: 30)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Color("AccentColor"))
                    .controlSize(.large)
                    .disabled(!model.hasContent)
                    .accessibilityShowsLargeContentViewer()
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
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

    /// 太さは押すたびに 細 → 中 → 太 と変わる。いまの段は、丸の大きさと下の小さな字で見せる。
    private var widthButton: some View {
        Button(action: model.cycleWidth) {
            VStack(spacing: 1) {
                Circle()
                    .fill(Color(uiColor: .label))
                    .frame(width: model.width.points + 3, height: model.width.points + 3)
                    .frame(height: 16)
                Text(model.width.label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
            }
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
