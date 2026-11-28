import SwiftUI

/// 描く画面の上に並べる綴り（要件 F-7）。新しい順。押すと描いた順に見られ、長押しで画像で保存・取り消し。
struct RecentStrip: View {
    let history: HistoryModel
    var onOpen: (StoredDoodle) -> Void
    var onRemove: (StoredDoodle) -> Void

    private static let height: CGFloat = 64

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("綴り")
                    .font(.subheadline.weight(.semibold))
                if !history.items.isEmpty {
                    Text("\(history.items.count)枚")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if history.items.isEmpty {
                // まだ一枚もないときは、並ぶ場所を点線の枠で見せる。
                Text("投函した一枚が、ここに新しい順で並びます")
                    .font(.footnote)
                    .foregroundStyle(Color(uiColor: Palette.note))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: Self.height)
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color(uiColor: Palette.note).opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    }
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(history.items) { doodle in
                            RecentCard(
                                doodle: doodle,
                                history: history,
                                height: Self.height,
                                onWidget: doodle.id == history.latestID,
                                onOpen: onOpen,
                                onRemove: onRemove
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
                .frame(height: Self.height + 4)
            }
        }
    }
}

private struct RecentCard: View {
    let doodle: StoredDoodle
    let history: HistoryModel
    let height: CGFloat
    let onWidget: Bool
    var onOpen: (StoredDoodle) -> Void
    var onRemove: (StoredDoodle) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let image = history.thumbnail(for: doodle, height: height - 12, dark: colorScheme == .dark, scale: displayScale)
        let size = doodle.meta.canvasSize
        let width = min(max(height * size.width / max(size.height, 1), height * 0.8), height * 2.8)
        Button {
            onOpen(doodle)
        } label: {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .padding(6)
                .frame(width: width, height: height)
                .background(Color(uiColor: Palette.paper), in: .rect(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if onWidget {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color("AccentColor"))
                            .padding(5)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    Text(NoteTime.string(for: doodle.meta.sentAt, relativeTo: .now))
                        .font(.system(size: 9, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color(uiColor: Palette.note))
                        .padding(5)
                }
                .shadow(color: .black.opacity(0.06), radius: 3, y: 1)
        }
        .buttonStyle(.plain)
        .contextMenu {
            ShareLink(item: DoodlePhoto(doodle: doodle), preview: SharePreview("\(doodle.meta.from) からの落書き", image: Image(uiImage: image))) {
                Label("画像で保存", systemImage: "square.and.arrow.down")
            }
            Button("取り消す", systemImage: "trash", role: .destructive) {
                onRemove(doodle)
            }
        }
        .accessibilityLabel(doodle.meta.accessibilityText(relativeTo: .now) + (onWidget ? "。いまウィジェットに出ている一枚" : ""))
        .accessibilityHint("押すと、描いた順に見られます")
    }
}
