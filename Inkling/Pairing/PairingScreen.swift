import SwiftUI
import UIKit

/// 相手の画面（要件 F-1・G-1・G-2・G-5）。相手を招待する・もらったリンクで参加する・相手ごとに解除する。
/// 相手は何人でも持てるが、どの相手とも2人ずつ。
/// リンクは一度だけ使えるもの。転送されても、最初に参加した1人のほかは入れない（要件 T-27）。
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
    /// 中身。描く画面からはシートで、設定からは一覧の先で出す（どちらも NavigationStack の中）。
    struct Content: View {
        @Environment(AppModel.self) private var app
        @State private var link = ""
        @State private var working = false
        @State private var error: String?
        @State private var copied = false
        @FocusState private var nameFocused: Bool

        var body: some View {
            Form {
                if app.status != .available {
                    unavailableSection
                }

                // まだ誰ともつながっていず、招待もしていない人にだけ、何が起きるかを図で見せる。
                if app.partners.isEmpty, app.waitingInvite == nil {
                    introSection
                }

                Section { nameRow }

                if !app.partners.isEmpty {
                    partnersSection
                }

                // 待っている招待は一度に1つ。相手が参加したら、次の招待を作れる。
                if let waiting = app.waitingInvite {
                    waitingSections(waiting)
                } else {
                    inviteSection
                }

                joinSection
            }
            .disabled(working)
            // 小さい機種ではキーボードが「招待する」を隠すので、なぞるだけでキーボードを下げられるようにする。
            .scrollDismissesKeyboard(.immediately)
            .overlay {
                if working { ProgressView() }
            }
            .navigationTitle("相手")
            .navigationBarTitleDisplayMode(.inline)
            .alert(
                "うまくいきませんでした",
                isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
            ) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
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
            // 招待が変わったら（相手が参加した・やめて作り直した）、「コピーしました」の印を戻す。
            .onChange(of: app.waitingInvite?.id) { _, _ in copied = false }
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

        /// 最初の場面。何が起きるかを小さな図で見せる（要件 F-22）。
        private var introSection: some View {
            Section {
                VStack(spacing: 4) {
                    PairingIllustration()
                    Text("描いた絵が、相手のホーム画面に届きます。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
        }

        // MARK: つながっている相手

        /// 相手の一覧。押すと、その相手の画面（つながった日・解除）を開く。相手の ♡ は朱（これまでの絵の相手の印とそろえる）。
        private var partnersSection: some View {
            Section {
                ForEach(app.partners) { group in
                    NavigationLink {
                        PartnerDetail(groupID: group.id)
                    } label: {
                        Label {
                            Text(group.partner(me: app.me)?.name ?? "相手")
                        } icon: {
                            Image(systemName: "heart.fill")
                                .foregroundStyle(Color(uiColor: InkColor.shu.swatchColor))
                        }
                    }
                }
            }
        }

        // MARK: 招待する

        /// ボタンは「招待する」の1つを大きく。相手がいても、同じボタンで次の相手を足せる（要件 F-1）。
        /// 招待された人の道（リンクを貼る）は、たたんで下に置く。
        private var inviteSection: some View {
            Section {
                Button {
                    create()
                } label: {
                    Label("招待する", systemImage: "link.badge.plus")
                        .font(.headline)
                        .foregroundStyle(canInvite ? Color("OnAccent") : Color(uiColor: .tertiaryLabel))
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.glassProminent)
                .tint(Color("AccentColor"))
                .controlSize(.large)
                .disabled(!canInvite)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } footer: {
                Text(inviteNote)
                    .padding(.top, 8)
            }
        }

        /// 招待すると何が要るかを先に伝える（リンクを使えるのは1人・何人でも足せる・登録は要らない。要件 F-22）。
        private var inviteNote: String {
            guard app.canAddPartner else { return "相手は \(PairRules.maxPairs) 人までです。" }
            return "できたリンクを相手に送ります。1つのリンクでつながるのは、1人だけです。相手は何人でも足せます。登録は要りません（iCloud を使います）。"
        }

        private var joinSection: some View {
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

        private var canInvite: Bool { canStart && app.canAddPartner }

        // MARK: 相手を待っている

        @ViewBuilder
        private func waitingSections(_ invite: CloudGroup) -> some View {
            Section {
                if let url = invite.shareURL {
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
                Text("このリンクで参加できるのは、最初の1人だけです。相手が参加すると、宛先に相手の名前が出ます。")
            }

            Section {
                Button("招待をやめる", role: .destructive) { cancel(invite) }
            }
        }

        // MARK: 操作

        private func create() {
            run {
                _ = try await CloudSync.shared.createPair()
            }
        }

        private func join() {
            guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
            run {
                try await CloudSync.shared.accept(url: url)
                link = ""
            }
        }

        private func cancel(_ invite: CloudGroup) {
            run {
                try await CloudSync.shared.leave(invite.id)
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

/// 相手1人の画面。つながった日と、解除（要件 F-9・T-18）。解除は相手ごとで、消えるのはその相手との絵だけ。
private struct PartnerDetail: View {
    let groupID: UUID
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var error: String?
    @State private var confirmingLeave = false

    private var group: CloudGroup? { app.cloudGroup(id: groupID) }
    private var name: String { group?.partner(me: app.me)?.name ?? "相手" }

    var body: some View {
        Form {
            if let pairedAt = group?.pairedAt {
                Section {
                    LabeledContent {
                        Text(pairedAt.formatted(date: .abbreviated, time: .omitted))
                    } label: {
                        Label("つながった日", systemImage: "calendar")
                    }
                }
            }

            // 説明は確かめの画面でだけ出す。
            Section {
                Button("解除する", role: .destructive) { confirmingLeave = true }
            }
        }
        .disabled(working)
        .overlay {
            if working { ProgressView() }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "解除しますか？",
            isPresented: $confirmingLeave,
            titleVisibility: .visible
        ) {
            Button("解除する", role: .destructive) { leave() }
            Button("やめる", role: .cancel) {}
        } message: {
            Text(leaveNote)
        }
        .alert(
            "うまくいきませんでした",
            isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
        ) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
        // 解除した・相手が解除した。もういない相手の画面は閉じる。
        .onChange(of: group == nil) { _, gone in
            if gone { dismiss() }
        }
    }

    /// 解除の前に、残したい絵を画像で保存できると伝える（要件 T-18・F-11）。
    /// ほかにも相手がいるときは、その相手との絵は残ると伝える。
    private var leaveNote: String {
        let others = app.partners.count > 1 ? "ほかの相手との絵は残ります。" : ""
        return "\(name)との絵が、相手の端末からもすべて消えます。\(others)残したい絵は、先に画像で保存できます。"
    }

    private func leave() {
        working = true
        Task {
            do {
                try await CloudSync.shared.leave(groupID)
            } catch {
                self.error = error.localizedDescription
            }
            await app.reload()
            working = false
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
