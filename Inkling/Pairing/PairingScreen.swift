import SwiftUI
import UIKit

/// ふたりで使う（カップル。要件 G-1・G-2・P-3）。招待のリンクを作る・もらったリンクで参加する・解除する。
/// リンクは一度だけ使えるもの。転送されても、最初に参加した1人のほかは入れない。
struct PairingScreen: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Content()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("閉じる", systemImage: "xmark") { dismiss() }
                    }
                }
        }
    }
}

extension PairingScreen {
    /// 中身。描く画面からはシートで、設定からは一覧の先で出す。
    struct Content: View {
        @Environment(AppModel.self) private var app
        @State private var link = ""
        @State private var working = false
        @State private var error: String?
        @State private var confirmingLeave = false
        @State private var copied = false
        @FocusState private var nameFocused: Bool

        private var couple: CloudGroup? { app.couple }

        var body: some View {
            Form {
                if app.status != .available {
                    unavailableSection
                }

                if let couple, couple.isPaired {
                    pairedSections(couple)
                } else if let couple, couple.isOwner {
                    Section { nameRow }
                    waitingSections(couple)
                } else {
                    startSections
                }
            }
            .disabled(working)
            // 小さい機種ではキーボードが「招待する」を隠すので、なぞるだけでキーボードを下げられるようにする。
            .scrollDismissesKeyboard(.immediately)
            .overlay {
                if working { ProgressView() }
            }
            .navigationTitle("ふたりで使う")
            .navigationBarTitleDisplayMode(.inline)
            .alert(
                "うまくいきませんでした",
                isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
            ) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
            .confirmationDialog(
                "解除しますか？",
                isPresented: $confirmingLeave,
                titleVisibility: .visible
            ) {
                Button("解除する", role: .destructive) { leave() }
                Button("やめる", role: .cancel) {}
            } message: {
                // 解除の前に、残したい絵を画像で保存できると伝える（要件 T-18・F-11）。
                Text("ふたりの絵が、相手の端末からもすべて消えます。残したい絵は、先に画像で保存できます。")
            }
            .onDisappear { app.pushProfile() }
            .onAppear {
                if app.displayName.isEmpty { nameFocused = true }
                if let notice = app.notice {
                    error = notice
                    app.clearNotice()
                }
            }
            .onChange(of: app.notice) { _, notice in
                if let notice {
                    error = notice
                    app.clearNotice()
                }
            }
        }

        // MARK: iCloud が使えないとき

        private var unavailableSection: some View {
            Section {
                Label {
                    Text(app.status == .checking ? "iCloud を確認しています…" : "iCloud にサインインしてください")
                } icon: {
                    Image(systemName: app.status == .checking ? "icloud" : "icloud.slash")
                }
                .foregroundStyle(.secondary)
            }
        }

        // MARK: まだ始めていない

        /// 最初の場面。何が起きるかを小さな図で見せ、ボタンは「招待する」の1つを大きく。
        /// 招待された人の道（リンクを貼る）は、たたんで下に置く。
        @ViewBuilder
        private var startSections: some View {
            Section {
                VStack(spacing: 4) {
                    PairingIllustration()
                    // 何が起きるかを一言で（要件 F-22）。
                    Text("描いた絵が、相手のホーム画面に届きます。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }

            Section { nameRow }

            Section {
                Button {
                    create()
                } label: {
                    Label("招待する", systemImage: "link.badge.plus")
                        .font(.headline)
                        .foregroundStyle(canStart ? Color("OnAccent") : Color(uiColor: .tertiaryLabel))
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.glassProminent)
                .tint(Color("AccentColor"))
                .controlSize(.large)
                .disabled(!canStart)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } footer: {
                // 招待すると何が要るかを先に伝える（登録は要らない・相手は1人）。
                Text("できたリンクを相手に送ります。つながるのは、ふたりだけです。登録は要りません（iCloud を使います）。")
                    .padding(.top, 8)
            }

            Section {
                DisclosureGroup {
                    joinRows
                } label: {
                    Label("リンクで参加", systemImage: "link")
                }
            }
        }

        @ViewBuilder
        private var joinRows: some View {
                TextField("もらったリンク", text: $link)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                HStack {
                    PasteButton(payloadType: URL.self) { urls in
                        if let url = urls.first { link = url.absoluteString }
                    }
                    .buttonBorderShape(.circle)
                    .labelStyle(.iconOnly)
                    Spacer()
                    Button { join() } label: {
                        Text("参加する").foregroundStyle(Color("OnAccent"))
                    }
                        .buttonStyle(.glassProminent)
                        .tint(Color("AccentColor"))
                        .disabled(!canStart || URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines))?.host == nil)
                }
        }

        /// 自分の名前。人の記号を付け、相手（♡）と対になるように見せる。名前は相手の画面に出る。
        private var nameRow: some View {
            Label {
                TextField("あなたの名前", text: Binding(get: { app.displayName }, set: { app.displayName = $0 }))
                    .textContentType(.nickname)
                    .submitLabel(.done)
                    .focused($nameFocused)
            } icon: {
                Image(systemName: "person.fill")
                    .foregroundStyle(Color(uiColor: Palette.note))
            }
            .accessibilityLabel("あなたの名前")
        }

        private var canStart: Bool {
            app.status == .available && !app.displayName.trimmingCharacters(in: .whitespaces).isEmpty
        }

        // MARK: 相手を待っている

        @ViewBuilder
        private func waitingSections(_ couple: CloudGroup) -> some View {
            Section {
                if let url = couple.shareURL {
                    ShareLink(item: url, subject: Text("Inkling"), message: Text("Inkling で絵を送り合おう")) {
                        Label("リンクを送る", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        UIPasteboard.general.url = url
                        copied = true
                    } label: {
                        Label(copied ? "コピーしました" : "リンクをコピー", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                } else {
                    ProgressView()
                }
            } header: {
                // 一度だけ使えるリンク（参加できるのは1人）。待っている間だけ砂時計を出す。
                Label("相手を待っています", systemImage: "hourglass")
            } footer: {
                Text("このリンクで参加できるのは、最初の1人だけです。相手が開くと、宛先が相手の名前に変わります。")
            }

            Section {
                Button("招待をやめる", role: .destructive) { leave() }
            }
        }

        // MARK: つながっている

        @ViewBuilder
        private func pairedSections(_ couple: CloudGroup) -> some View {
            // 自分と相手を1つの枠に並べる。相手の ♡ は朱（これまでの絵の相手の印とそろえる）。
            Section {
                nameRow
                LabeledContent {
                    if let pairedAt = couple.pairedAt {
                        Text(pairedAt.formatted(date: .abbreviated, time: .omitted))
                    }
                } label: {
                    Label {
                        Text(couple.partner(me: app.me)?.name ?? "相手")
                    } icon: {
                        Image(systemName: "heart.fill")
                            .foregroundStyle(Color(uiColor: InkColor.shu.swatchColor))
                    }
                }
            }

            // 解除するとふたりとも全部消える（要件 T-18）。説明は確かめの画面でだけ出す。
            Section {
                Button("解除する", role: .destructive) { confirmingLeave = true }
            }
        }

        // MARK: 操作

        private func create() {
            run {
                _ = try await CloudSync.shared.createCouple()
            }
        }

        private func join() {
            guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
            run {
                try await CloudSync.shared.accept(url: url)
                link = ""
            }
        }

        private func leave() {
            guard let couple else { return }
            run {
                try await CloudSync.shared.leave(couple.id)
            }
        }

        private func run(_ action: @escaping @MainActor () async throws -> Void) {
            nameFocused = false
            working = true
            Task {
                // 名前を先に渡してから始める（参加した直後の Device に名前が載るように）。
                await app.syncProfile()
                do {
                    try await action()
                } catch {
                    self.error = error.localizedDescription
                }
                await app.reload()
                working = false
            }
        }
    }
}

#Preview {
    PairingScreen()
        .environment(AppModel())
}

/// ふたりで始める場面の小さな図。左のウィジェットの ♡ が、点線の弧を通って右のウィジェットへ渡る。
private struct PairingIllustration: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false

    var body: some View {
        ZStack {
            HStack(spacing: 84) {
                card(opacity: 1)
                card(opacity: arrived ? 1 : 0.25)
            }
            Arc()
                .stroke(Color("AccentColor").opacity(0.6), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [1, 6]))
                .frame(width: 120, height: 34)
                .offset(y: -50)
            Image(systemName: "paperplane.fill")
                .font(.system(size: 15))
                .foregroundStyle(Color("AccentColor"))
                .offset(y: -66)
        }
        .frame(height: 150)
        .padding(.top, 8)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { arrived = true; return }
            withAnimation(.easeInOut(duration: 1.6).delay(0.4)) { arrived = true }
        }
    }

    private func card(opacity: Double) -> some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color(uiColor: Palette.paper))
            .frame(width: 76, height: 76)
            .shadow(color: .black.opacity(0.10), radius: 8, y: 4)
            .overlay {
                Heart()
                    .stroke(Color(uiColor: InkColor.shu.swatchColor), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    .frame(width: 32, height: 28)
                    .opacity(opacity)
            }
    }

    /// 2つのウィジェットの上を渡る弧。
    private struct Arc: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY), control: CGPoint(x: rect.midX, y: rect.minY - rect.height * 0.6))
            return path
        }
    }

    /// 手で描いたような ♡。
    private struct Heart: Shape {
        func path(in rect: CGRect) -> Path {
            let w = rect.width, h = rect.height
            var path = Path()
            path.move(to: CGPoint(x: w * 0.5, y: h * 0.95))
            path.addCurve(to: CGPoint(x: 0, y: h * 0.3), control1: CGPoint(x: w * 0.15, y: h * 0.72), control2: CGPoint(x: 0, y: h * 0.52))
            path.addCurve(to: CGPoint(x: w * 0.5, y: h * 0.22), control1: CGPoint(x: 0, y: h * 0.02), control2: CGPoint(x: w * 0.38, y: -h * 0.02))
            path.addCurve(to: CGPoint(x: w, y: h * 0.3), control1: CGPoint(x: w * 0.62, y: -h * 0.02), control2: CGPoint(x: w, y: h * 0.02))
            path.addCurve(to: CGPoint(x: w * 0.5, y: h * 0.95), control1: CGPoint(x: w, y: h * 0.52), control2: CGPoint(x: w * 0.85, y: h * 0.72))
            return path.offsetBy(dx: rect.minX, dy: rect.minY)
        }
    }
}
