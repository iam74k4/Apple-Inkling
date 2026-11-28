import SwiftUI

/// 下に浮く道具の帯。色・太さ・消しゴムをひとつのガラスにまとめ、投函はその下の目立つボタンにする。
/// ガラスは操作の層にだけ使い、紙（中身）には使わない。
struct InkToolbar: View {
    @Bindable var model: CanvasModel
    var onPost: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    ForEach(InkColor.allCases) { ink in
                        colorButton(ink)
                    }
                    Divider()
                        .frame(height: 26)
                        .padding(.horizontal, 2)
                    widthButton
                    eraserButton
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular.interactive(), in: .capsule)

                Button(action: onPost) {
                    Label("投函", systemImage: "paperplane.fill")
                        .font(.headline)
                        .frame(maxWidth: 220)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.glassProminent)
                .tint(Color("AccentColor"))
                .controlSize(.large)
                .disabled(!model.hasStrokes)
            }
        }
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
        }
        .buttonStyle(.plain)
        .accessibilityLabel("インク：\(ink.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var widthButton: some View {
        Button(action: model.cycleWidth) {
            // .primary はガラスの上で薄く混ざるので、文字の色をそのまま使う。
            Circle()
                .fill(Color(uiColor: .label))
                .frame(width: model.width.points + 3, height: model.width.points + 3)
                .frame(width: 32, height: 32)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("太さ：\(model.width.label)")
    }

    private var eraserButton: some View {
        Button {
            model.erasing.toggle()
        } label: {
            Image(systemName: model.erasing ? "eraser.fill" : "eraser")
                .font(.title3)
                .frame(width: 32, height: 32)
                .foregroundStyle(model.erasing ? Color("AccentColor") : .primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("消しゴム")
        .accessibilityAddTraits(model.erasing ? .isSelected : [])
    }
}
