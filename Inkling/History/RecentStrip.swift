import SwiftUI

/// 描く画面の上に並べる、これまでの絵（要件 F-7）。新しい順。押すと描いた順に見られ、長押しで画像で保存・取り消し。
/// 見出しや時刻の文字は出さない（時刻は再生の画面と VoiceOver で分かる）。まだ1枚も無ければ並び自体を出さない。
/// ふたりで使うときは、相手の絵に相手の名前の頭文字を付ける（返事の ♡ と見分けられるように）。取り消せるのは自分の絵だけ（要件 F-8）。
/// まだ開いていない相手の絵には朱の点を、iCloud に送れなかった自分の絵には「!」を付ける（長押しで、もう一度送れる）。
/// 自分の絵に相手が返事をしたら、右下に朱の丸でそのスタンプを出す（要件 F-5）。
/// 時刻を決めて送った自分の絵は、届くまで下に時刻を出す（要件 F-21）。相手の絵は通報できる（要件 F-9）。
struct RecentStrip: View {
    let history: HistoryModel
    let me: String?
    let shared: Bool
    /// 自分の絵ごとの、相手の返事（付けた順）。
    var replies: [UUID: [ReactionKind]] = [:]
    var partnerName = "相手"
    /// 紙から飛んでくる途中の絵。着くまで並びの中では隠しておく。
    var landingID: UUID?
    /// 着いたばかりの絵。✓ を少しだけ出す。
    var checkedID: UUID?
    var onOpen: (StoredDoodle) -> Void
    var onRemove: (StoredDoodle) -> Void
    var onReport: (StoredDoodle) -> Void = { _ in }
    /// 送れなかった一枚を、もう一度送る。
    var onRetry: (StoredDoodle) -> Void = { _ in }

    static let height: CGFloat = 64

    /// 並びの中の1枚の大きさ。高さはそろえ、幅は紙の縦横の比に合わせる（極端に細長くはしない）。
    static func cardSize(for doodle: StoredDoodle) -> CGSize {
        let size = doodle.meta.canvasSize
        let width = min(max(height * size.width / max(size.height, 1), height * 0.8), height * 2.8)
        return CGSize(width: width, height: height)
    }

    var body: some View {
        if !history.items.isEmpty {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    ForEach(history.items) { doodle in
                        RecentCard(
                            doodle: doodle,
                            history: history,
                            height: Self.height,
                            onWidget: doodle.id == history.latestID,
                            shared: shared,
                            fromPartner: shared && !doodle.meta.isMine(me: me),
                            isNew: history.newIDs.contains(doodle.id),
                            failed: history.failedIDs.contains(doodle.id),
                            replies: replies[doodle.id] ?? [],
                            partnerName: partnerName,
                            checked: doodle.id == checkedID,
                            onOpen: onOpen,
                            onRemove: onRemove,
                            onReport: onReport,
                            onRetry: onRetry
                        )
                        .opacity(doodle.id == landingID ? 0 : 1)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            // 角の印が並びの外に少しはみ出すので、切らずに描く。
            .scrollClipDisabled()
            .frame(height: Self.height + 4)
            .accessibilityLabel("これまでの絵、\(history.items.count)枚")
        }
    }
}

private struct RecentCard: View {
    let doodle: StoredDoodle
    let history: HistoryModel
    let height: CGFloat
    let onWidget: Bool
    /// ふたりの絵か（取り消すと相手の画面からも消える）。
    let shared: Bool
    /// 相手が描いた絵か。
    let fromPartner: Bool
    /// まだ開いていない相手の絵か。
    let isNew: Bool
    /// iCloud に送れなかった自分の絵か。
    let failed: Bool
    /// 自分の絵への、相手の返事。
    let replies: [ReactionKind]
    let partnerName: String
    /// 送ったばかりの絵か（✓ を出す）。
    let checked: Bool
    var onOpen: (StoredDoodle) -> Void
    var onRemove: (StoredDoodle) -> Void
    var onReport: (StoredDoodle) -> Void
    var onRetry: (StoredDoodle) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let image = history.thumbnail(for: doodle, height: height - 12, dark: colorScheme == .dark, scale: displayScale)
        let width = RecentStrip.cardSize(for: doodle).width
        Button {
            onOpen(doodle)
        } label: {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .padding(6)
                .frame(width: width, height: height)
                .background(Color(uiColor: Palette.paper), in: .rect(cornerRadius: 12, style: .continuous))
                // ウィジェットに出ている印。絵に重ならないよう、角に紙の色の小さな丸で置く。
                .overlay(alignment: .topLeading) {
                    if onWidget {
                        Badge(symbol: "widget.small", color: Color("AccentColor"))
                            .offset(x: -4, y: -4)
                    }
                }
                // 相手の絵の印。相手の名前の頭文字（返事の ♡ と取り違えないように、記号は使わない）。
                .overlay(alignment: .bottomLeading) {
                    if fromPartner {
                        Badge(text: String(partnerName.prefix(1)), color: Color(uiColor: InkColor.shu.swatchColor))
                            .offset(x: -4, y: 4)
                    }
                }
                // まだ開いていない相手の絵。朱の点。
                .overlay(alignment: .topTrailing) {
                    if isNew {
                        Circle()
                            .fill(Color(uiColor: InkColor.shu.swatchColor))
                            .frame(width: 10, height: 10)
                            .overlay { Circle().strokeBorder(Color(uiColor: Palette.paper), lineWidth: 2) }
                            .offset(x: 3, y: -3)
                            .accessibilityHidden(true)
                    }
                }
                // iCloud に送れなかった絵。
                .overlay(alignment: .topTrailing) {
                    if failed {
                        Badge(symbol: "exclamationmark", color: Color(uiColor: InkColor.shu.inkColor), filled: true)
                            .offset(x: 5, y: -5)
                    }
                }
                // 相手の返事。いちばん新しいスタンプを、朱の丸に抜いて出す。
                .overlay(alignment: .bottomTrailing) {
                    if let reply = replies.last {
                        Badge(symbol: reply.symbol, color: Color(uiColor: InkColor.shu.swatchColor), filled: true)
                            .offset(x: 5, y: 5)
                    }
                }
                // 時刻を決めて送り、まだ届いていない絵。届く時刻を下に出す。
                .overlay(alignment: .bottom) {
                    if let deliverAt = doodle.meta.deliverAt, !fromPartner, doodle.meta.isWaiting(at: history.listedAt) {
                        WaitingBadge(time: NoteTime.upcoming(deliverAt, relativeTo: history.listedAt))
                            .offset(y: 6)
                    }
                }
                // 送ったばかりの印。
                .overlay(alignment: .topTrailing) {
                    if checked {
                        Badge(symbol: "checkmark", color: Color("AccentColor"), filled: true)
                            .offset(x: 5, y: -5)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .shadow(color: .black.opacity(0.06), radius: 3, y: 1)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if failed {
                Button("もう一度送る", systemImage: "arrow.clockwise") {
                    onRetry(doodle)
                }
            }
            ShareLink(item: DoodlePhoto(doodle: doodle), preview: SharePreview(doodle.meta.title(mine: !fromPartner), image: Image(uiImage: image))) {
                Label("画像で保存", systemImage: "square.and.arrow.down")
            }
            if fromPartner {
                Button("通報する", systemImage: "exclamationmark.bubble", role: .destructive) {
                    onReport(doodle)
                }
            } else {
                // ふたりの絵は相手からも消える「取り消し」、ひとり使いの絵はただ「消す」。
                Button(shared ? "取り消す" : "消す", systemImage: "trash", role: .destructive) {
                    onRemove(doodle)
                }
            }
        }
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("押すと、描いた順に見られます")
    }
}

private extension RecentCard {
    var accessibilityText: String {
        var text = doodle.meta.accessibilityText(relativeTo: .now, mine: !fromPartner)
        if isNew { text = "新しい絵。" + text }
        if failed { text += "。送れませんでした。長押しで、もう一度送れます" }
        if let deliverAt = doodle.meta.deliverAt, !fromPartner, doodle.meta.isWaiting(at: history.listedAt) {
            text += "。\(NoteTime.upcoming(deliverAt, relativeTo: history.listedAt)) に届きます"
        }
        if !replies.isEmpty {
            text += "。\(partnerName) からの返事：\(replies.map(\.name).joined(separator: "、"))"
        }
        if onWidget { text += "。ウィジェットに表示中" }
        return text
    }
}

/// 届くのを待っている絵の下に出す、届く時刻。
private struct WaitingBadge: View {
    let time: String

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "clock")
            Text(time)
        }
            .font(.system(size: 9, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(Color("AccentColor"))
            .padding(.horizontal, 6)
            .frame(height: 16)
            .background(Color(uiColor: Palette.paper), in: .capsule)
            .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
            .fixedSize()
            .accessibilityHidden(true)
    }
}

/// 絵の角に置く小さな印。紙の色の丸の上に記号を置き、絵と重ならないように見せる。
/// filled のときは色の丸に記号を抜いて、目立たせる（送ったばかりの ✓）。
private struct Badge: View {
    var symbol: String?
    var text: String?
    let color: Color
    var filled = false

    init(symbol: String, color: Color, filled: Bool = false) {
        self.symbol = symbol
        self.color = color
        self.filled = filled
    }

    /// 記号の代わりに1文字を置く（相手の名前の頭文字）。
    init(text: String, color: Color) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Group {
            if let symbol {
                Image(systemName: symbol)
            } else {
                Text(text ?? "")
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
            .font(.system(size: filled ? 10 : (text == nil ? 8 : 10), weight: .bold))
            .foregroundStyle(filled ? Color("OnAccent") : color)
            .frame(width: filled ? 22 : 18, height: filled ? 22 : 18)
            .background(filled ? color : Color(uiColor: Palette.paper), in: .circle)
            .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
            .accessibilityHidden(true)
    }
}
