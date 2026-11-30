import SwiftUI

/// 相手の見え方の見本（要件 D-2）。宛先の人がいま置いているウィジェットごとに、描いている紙をそのまま縮めて出す。
/// 本物と同じ比の枠に、本物と同じ描き方（ロック画面は白一色で線を太らせる）で収める。
/// ホーム画面の見本を押すと、紙をその形にする。
struct RecipientPreviewRow: View {
    let model: CanvasModel
    let placements: [WidgetPlacement: WidgetSizeRecord]
    let paperSize: CGSize
    let solo: Bool

    /// 押せる大きさ（44pt）にそろえる。
    static let chipHeight: CGFloat = 44

    var body: some View {
        // 宛先の人がまだウィジェットを置いていなければ、何も出さない（案内の文字も出さない）。
        if placements.isEmpty {
            Color.clear
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
        } else {
            ScrollView(.horizontal) {
                RecipientPreviewChips(model: model, placements: placements, paperSize: paperSize, solo: solo)
                    .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 見本を横に並べたもの。小 → 中 → 大 → ロック画面の順。
struct RecipientPreviewChips: View {
    let model: CanvasModel
    let placements: [WidgetPlacement: WidgetSizeRecord]
    let paperSize: CGSize
    let solo: Bool

    var body: some View {
        HStack(spacing: 8) {
            ForEach(WidgetPlacement.allCases.filter { placements[$0] != nil }) { placement in
                if let content = placements[placement] {
                    PreviewChip(
                        model: model,
                        placement: placement,
                        content: CGSize(width: content.width, height: content.height),
                        paperSize: paperSize,
                        selected: placement.paperShape == model.shape,
                        solo: solo
                    )
                }
            }
        }
    }
}

/// 見本1つ。高さをそろえ、幅は本物のウィジェットの縦横の比にする。
private struct PreviewChip: View {
    let model: CanvasModel
    let placement: WidgetPlacement
    /// 本物のウィジェットの、絵が入る枠の寸法。
    let content: CGSize
    let paperSize: CGSize
    let selected: Bool
    let solo: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let outer = placement.outerSize(forContent: content)
        let scale = RecipientPreviewRow.chipHeight / max(outer.height, 1)
        let inner = CGSize(width: content.width * scale, height: content.height * scale)
        let corner = RecipientPreviewRow.chipHeight * (placement.isLockScreen ? 0.2 : 0.24)

        // 何も描いていないときは、ウィジェットの形の薄い輪郭だけを出す（白い四角や黒い帯が並ぶと、壊れて見えるため）。
        let empty = !model.hasContent
        let chip = Group {
            if placement.isLockScreen {
                VStack(alignment: .leading, spacing: 0) {
                    picture(fitting: inner)
                    // 添え書き（送り主と時刻）の場所（要件 D-4）。
                    let footer = WidgetLayout.accessoryFooter * scale
                    Capsule()
                        .fill(Color.white.opacity(empty || footer < 3 ? 0 : 0.5))
                        .frame(width: inner.width * 0.35, height: max(1, footer * 0.3))
                        .frame(height: footer, alignment: .bottom)
                }
                    .padding(WidgetLayout.accessoryInset * scale)
                    .background(empty ? Color.clear : Color.black.opacity(0.78), in: .rect(cornerRadius: corner, style: .continuous))
                    // ロック画面の見本だと分かるように、角に小さな鍵を置く。
                    .overlay(alignment: .topLeading) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(empty ? Color(uiColor: Palette.note) : .white.opacity(0.7))
                            .padding(5)
                    }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    picture(fitting: inner)
                    // 添え書き（送り主と時刻）の場所。見本が小さすぎるときは出さない。
                    let footer = WidgetLayout.footer * scale
                    Capsule()
                        .fill(Color(uiColor: Palette.note).opacity(footer >= 3 ? 0.5 : 0))
                        .frame(width: inner.width * 0.35, height: max(1, footer * 0.25))
                        .frame(height: footer, alignment: .bottom)
                }
                .padding(WidgetLayout.inset * scale)
                .background(empty ? Color.clear : Color(uiColor: Palette.paper), in: .rect(cornerRadius: corner, style: .continuous))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(borderColor(empty: empty), lineWidth: selected ? 1.5 : (empty ? 1 : 0.5))
        }
        .shadow(color: .black.opacity(empty ? 0 : 0.06), radius: 2, y: 1)

        let label = "\(solo ? "自分" : "相手")の\(placement.label)での見え方"
        if let shape = placement.paperShape {
            Button {
                model.requestShape(shape)
            } label: {
                chip
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityHint("押すと、紙をこの形にします")
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            // ロック画面は紙の形ではないので、押せない見本にする（使えないボタンにすると薄く表示されるため）。
            chip
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
        }
    }

    /// 縁の色。選んでいる形は藍。暗い表示のロック画面の見本は、地の色に沈まないよう白の縁を付ける。
    private func borderColor(empty: Bool) -> Color {
        if selected { return Color("AccentColor") }
        if placement.isLockScreen && colorScheme == .dark && !empty { return .white.opacity(0.15) }
        return Color(uiColor: Palette.note).opacity(empty ? 0.4 : 0.25)
    }

    /// 描いている紙を、本物のウィジェットと同じ描き方で縮めた絵。
    private func picture(fitting size: CGSize) -> some View {
        // 線や文字が変わるたびに描き直す。
        _ = model.revision
        let style: DrawingRenderer.Style =
            if placement.isLockScreen { .mono }
            else if colorScheme == .dark { .dark }
            else { .light }
        let key = "\(placement.rawValue)-\(style)-\(size.width)x\(size.height)-\(paperSize.width)x\(paperSize.height)-\(displayScale)"
        let image = paperSize.width > 0 && paperSize.height > 0
            ? model.previewImage(key: key) {
                DrawingRenderer.image(
                    of: model.canvas.drawing,
                    texts: model.texts,
                    canvasSize: paperSize,
                    fitting: size,
                    displayScale: displayScale,
                    style: style
                )
            }
            : UIImage()
        return Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .frame(width: size.width, height: size.height)
    }
}
