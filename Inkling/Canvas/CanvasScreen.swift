import PencilKit
import SwiftUI
import WidgetKit

/// 描く画面（最初の画面）。
/// 上から、これまでの絵（新しい順）→ 紙（相手のウィジェットの形）→ 見え方の見本と紙の形 → 道具の帯（Liquid Glass）。
/// 上のバーの真ん中には宛先（グループ）を出し、押すと切り替えられる（要件 G-5）。
struct CanvasScreen: View {
    @Environment(AppModel.self) private var app
    @State private var model = CanvasModel()
    @State private var history = HistoryModel()
    @State private var replaying: StoredDoodle?
    @State private var removing: StoredDoodle?
    @State private var reporting: StoredDoodle?
    /// 時刻を決めて送るシート（要件 F-21）。
    @State private var pickingTime = false
    @State private var postCount = 0
    /// 送った絵が、紙から上の並びへ飛んでいく途中の絵（要件 F-18）。
    @State private var flying: FlyingDoodle?
    /// 並びに着いたばかりの絵。✓ を少しだけ出す。
    @State private var checkedID: UUID?
    /// 紙の枠（描く画面の中の座標）。飛ぶ絵の出発点。
    @State private var paperFrame: CGRect = .zero
    @State private var showingSettings = false
    @State private var showingPairing = false
    /// 開いている、初めての人への案内（要件 F-22）。
    @State private var guide: GuideStep?
    @State private var paperSize: CGSize = .zero
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    private var group: DoodleGroup { app.currentGroup }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                // 初めての人への案内。済んだものは出さないので、ふだんは何も出ない（要件 F-22）。
                if !app.pendingGuides.isEmpty {
                    GuideChips(steps: app.pendingGuides) { openGuide($0) }
                }
                RecentStrip(
                    history: history,
                    me: app.me,
                    shared: group.kind != .solo,
                    replies: replies,
                    partnerName: group.name,
                    landingID: flying?.id,
                    checkedID: checkedID,
                    onOpen: { replaying = $0 },
                    onRemove: { removing = $0 },
                    onReport: { reporting = $0 },
                    onRetry: { retry($0) }
                )
                paper
            }
            .coordinateSpace(.named(Self.space))
            .overlay(alignment: .topLeading) { flyingView }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 8)
            .background(Color(uiColor: Palette.ground).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) {
                InkToolbar(model: model, onText: { model.beginNewText(paperSize: paperSize) }, onPost: { post() }, schedule: schedule)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            // この画面はキーボードに合わせて縮めない。文字を打つのはシートの中だけで、紙や道具の帯が動く必要がない。
            // 縮めると、小さい機種（SE）では文字のシートの後ろで紙が 35pt 四方ほどまで縮んでから戻る（要件 F-15・J-8）。
            .ignoresSafeArea(.keyboard)
            .sensoryFeedback(.success, trigger: postCount)
            .sheet(item: $replaying) { doodle in
                ReplayScreen(doodle: doodle)
            }
            .sheet(item: $model.editingText) { item in
                TextEditorSheet(model: model, item: item)
                    .presentationDetents([.height(300)])
            }
            .sheet(isPresented: $showingSettings) {
                SettingsScreen()
            }
            .sheet(isPresented: $showingPairing) {
                PairingScreen()
            }
            .sheet(item: $guide) { step in
                GuideSheet(step: step)
                    .presentationDetents([.medium])
            }
            // 招待の画面を一度開いたら、招待の案内はもう出さない（どの入口から開いても）。
            .onChange(of: showingPairing) { _, showing in
                if showing { app.markGuideSeen(.invite) }
            }
            .sheet(isPresented: $pickingTime) {
                DeliveryTimeSheet(initial: app.partnerMorning() ?? .now.addingTimeInterval(60 * 60), partnerTimeZone: app.partnerTimeZone()) { date in
                    post(deliverAt: date)
                }
                .presentationDetents([.large])
            }
            .reportDialog(for: $reporting)
            .confirmationDialog(
                removingShared ? "この絵を取り消しますか？" : "この絵を消しますか？",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                titleVisibility: .visible,
                presenting: removing
            ) { doodle in
                Button(removingShared ? "取り消す" : "消す", role: .destructive) { remove(doodle) }
                Button("やめる", role: .cancel) {}
            } message: { _ in
                // ふたりの絵は相手の画面からも消えるので、そのときだけ一言添える。
                if removingShared { Text("相手の画面からも消えます。") }
            }
            .alert(
                "送れませんでした",
                isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.clearError() } })
            ) {
                Button("OK") { model.clearError() }
            } message: {
                Text(model.lastError ?? "")
            }
            .alert(
                "取り消せませんでした",
                isPresented: Binding(get: { history.lastError != nil }, set: { if !$0 { history.clearError() } })
            ) {
                Button("OK") { history.clearError() }
            } message: {
                Text(history.lastError ?? "")
            }
            // 相手が解除した・参加できなかった、などの知らせ（シートを開いていないときだけ。
            // シートの下からは出せず、設定の中の相手の画面が同じ知らせを出すため）。
            .alert(
                "お知らせ",
                isPresented: Binding(get: { app.notice != nil && !showingPairing && !showingSettings }, set: { if !$0 { app.clearNotice() } })
            ) {
                Button("OK") { app.clearNotice() }
            } message: {
                Text(app.notice ?? "")
            }
            .task {
                history.groupID = app.selectedGroupID
                history.me = app.me
                await app.refreshPlacedWidgets()
                await app.reload()
                history.me = app.me
                history.groupID = app.selectedGroupID
                model.useRecipientSizes(app.recipientWidgetSizes)
                app.pushProfile()
            }
            // iCloud から一枚・グループが変わったら、すぐ画面を変える（要件 R-1・T-29）。
            .onReceive(NotificationCenter.default.publisher(for: .cloudDidChange)) { _ in
                Task {
                    await app.reload()
                    history.me = app.me
                    history.groupID = app.selectedGroupID
                    history.reload()
                    model.useRecipientSizes(app.recipientWidgetSizes)
                    // 押した通知の一枚が、取りに行って綴りに入ったかもしれない。
                    openPendingNotification()
                }
            }
            .onChange(of: app.selectedGroupID) { _, newValue in
                history.groupID = newValue
                model.useRecipientSizes(app.recipientWidgetSizes)
            }
            // 相手が時刻を決めて送った一枚は、その時刻になったら並べ、ウィジェットにも出す（要件 F-21・T-38）。
            .task(id: history.nextArrival) {
                guard let arrival = history.nextArrival else { return }
                try? await Task.sleep(for: .seconds(max(arrival.timeIntervalSinceNow, 0) + 0.5))
                guard !Task.isCancelled else { return }
                history.reload()
                app.refreshWidget()
            }
            // ウィジェットを押したときは、ウィジェットに出ていたその一枚を描いた順に見せる（要件 F-20）。
            .onOpenURL { url in
                if let doodle = Self.doodle(for: url) { replaying = doodle }
            }
            // 通知を押したときも、その一枚を描いた順に見せる（要件 F-20）。通知から起きた直後の分は、画面ができたときに受け取る。
            .onReceive(NotificationCenter.default.publisher(for: NotificationRouter.didRequestOpen)) { _ in
                openPendingNotification()
            }
            .onAppear { openPendingNotification() }
            // 相手の一枚を開いたら、新しく届いた印を外す。
            .onChange(of: replaying?.id) { _, _ in
                if let replaying { history.markSeen(replaying) }
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    history.reload()
                    // ウィジェットを置いたり外したりした後に戻ってきたとき、紙の形を合わせ直し、
                    // 自分のウィジェットが変わっていれば相手に渡す（要件 D-2・T-30）。
                    Task {
                        await app.refreshPlacedWidgets()
                        model.useRecipientSizes(app.recipientWidgetSizes)
                        app.pushProfile()
                    }
                    // アプリを開いたときにも、ウィジェットを描き直させる（要件 T-12）。
                    WidgetCenter.shared.reloadAllTimelines()
                    // 開いている間に届いた一枚は、待たずに取りに行く（要件 R-1）。
                    Task { await CloudSync.shared.refresh() }
                    // 通知の許可を iOS の設定で変えたかもしれない。ウィジェットを置いた・外したかもしれない（トークンが変わる）。
                    // どちらも中継の受け取る側の登録に渡す（要件 F-4・T-31）。
                    Task {
                        // 起動のときに中継へ届かず、鍵の ID を相手に渡せていなければ、ここでやり直す（要件 T-3）。
                        await RelayKey.refresh()
                        await NotificationPermission.refreshAlerts()
                        await RelayClient.shared.syncInbox()
                    }
                case .background:
                    model.saveDraftNow()
                default:
                    break
                }
            }
        }
    }

    // MARK: 紙

    /// 紙と、そのすぐ下の形の切り替えを1つにまとめ、残りの場所の真ん中に置く。
    private var paper: some View {
        GeometryReader { proxy in
            let rowHeight: CGFloat = 48
            let size = Self.fit(model.paperAspect, in: CGSize(width: proxy.size.width, height: max(proxy.size.height - rowHeight - 12, 0)))
            VStack(spacing: 12) {
                PaperCanvas(canvas: model.canvas)
                    .frame(width: size.width, height: size.height)
                    .overlay {
                        if !model.hasContent {
                            VStack(spacing: 10) {
                                Image(systemName: "hand.draw")
                                    .font(.system(size: 34, weight: .light))
                                    .foregroundStyle(Color(uiColor: Palette.note).opacity(0.6))
                                    .accessibilityHidden(true)
                                // まだ1枚も無い間だけ、送り方を一言で出す（要件 F-22）。
                                if history.items.isEmpty {
                                    Text("指で描いて、紙飛行機で送る")
                                        .font(.footnote)
                                        .foregroundStyle(Color(uiColor: Palette.note))
                                }
                            }
                            .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        TextLayer(model: model, paperSize: size)
                    }
                    .background(Color(uiColor: Palette.paper))
                    .clipShape(.rect(cornerRadius: 26, style: .continuous))
                    .shadow(color: .black.opacity(0.10), radius: 18, y: 8)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { paperFrame = $0 }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("描く紙")
                shapeRow
                    .frame(width: max(size.width, 240), height: rowHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { paperSize = size }
            .onChange(of: size) { _, newValue in paperSize = newValue }
        }
    }

    /// 紙のすぐ下の段。左に宛先のウィジェットでの見え方の見本、右に紙の形の切り替え（要件 D-2）。
    private var shapeRow: some View {
        HStack(spacing: 12) {
            RecipientPreviewRow(
                model: model,
                placements: app.recipientWidgetSizes,
                paperSize: paperSize,
                solo: group.kind == .solo
            )
            Picker("紙の形", selection: Binding(get: { model.shape }, set: { model.requestShape($0) })) {
                ForEach(PaperShape.allCases) { shape in
                    Label(shape.label, systemImage: shape.symbol)
                        .labelStyle(.iconOnly)
                        .tag(shape)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 150)
            .accessibilityLabel(group.kind == .solo ? "紙の形（自分のウィジェットの形）" : "紙の形（相手のウィジェットの形）")
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    // MARK: 上のバー

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Menu {
                Picker("宛先", selection: Binding(get: { app.selectedGroupID }, set: { app.selectedGroupID = $0 })) {
                    ForEach(app.destinations) { destination in
                        // まだ開いていない絵がある宛先は、記号を塗りつぶして知らせる。
                        let hasNew = history.groupsWithNew.contains(destination.id)
                        Label(destination.name, systemImage: destination.kind == .solo ? "person" : (hasNew ? "heart.fill" : "heart"))
                            .tag(destination.id)
                    }
                }
                Divider()
                // 同じ所から、相手を足せる（要件 G-5・F-1）。開くのは相手の画面（招待・参加・相手ごとの解除）。
                Button(app.hasPartner ? "相手を足す…" : "相手を招待…", systemImage: "person.badge.plus") {
                    showingPairing = true
                }
            } label: {
                HStack(spacing: 3) {
                    // ほかの宛先に、まだ開いていない絵があるときの朱の点。
                    if newElsewhere {
                        Circle()
                            .fill(Color(uiColor: InkColor.shu.swatchColor))
                            .frame(width: 7, height: 7)
                    }
                    Text("\(group.name)へ")
                        .font(.headline)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
            }
            .accessibilityLabel(newElsewhere ? "宛先：\(group.name)。ほかの宛先に新しい絵があります" : "宛先：\(group.name)")
            .accessibilityHint("押すと、宛先を切り替えられます")
        }
        // まだ相手がいなければ、始める入口を左上に記号で出す（メニューの奥に隠さない）。
        if !app.hasPartner {
            ToolbarItem(placement: .topBarLeading) {
                Button("相手を招待", systemImage: "person.2.badge.plus") {
                    showingPairing = true
                }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("ひとつ戻す", systemImage: "arrow.uturn.backward", action: model.undo)
                .disabled(!model.canUndo)
            // 紙を白に戻す。「ひとつ戻す」で元に戻せる。
            Button("白に戻す", systemImage: "trash", action: model.clearPaper)
                .disabled(!model.hasContent)
            Button("設定", systemImage: "gearshape") {
                showingSettings = true
            }
        }
    }

    // MARK: 送ったときの動き（要件 F-18）

    // 座標の名前。形を測る閉じた処理（Sendable）からも読めるように、どのアクターにも属さないものにする。
    private nonisolated static let space = "canvas"

    /// 紙から上の並びへ飛んでいく絵。文字の知らせは出さない。
    struct FlyingDoodle: Identifiable {
        let id: UUID
        let image: UIImage
        var frame: CGRect
        var corner: CGFloat
    }

    @ViewBuilder
    private var flyingView: some View {
        if let flying {
            Image(uiImage: flying.image)
                .resizable()
                .scaledToFit()
                .padding(flying.corner / 2)
                .frame(width: flying.frame.width, height: flying.frame.height)
                .background(Color(uiColor: Palette.paper), in: .rect(cornerRadius: flying.corner, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: flying.corner, y: flying.corner / 3)
                .offset(x: flying.frame.minX, y: flying.frame.minY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// 送った絵を、紙の位置から並びの先頭（新しい絵が入る所）まで飛ばし、着いたら ✓ を少しだけ出す。
    private func fly(_ doodle: StoredDoodle) {
        guard !reduceMotion, paperFrame.width > 0 else {
            showCheck(doodle.id)
            return
        }
        let image = DrawingRenderer.image(
            of: doodle.drawing,
            texts: doodle.meta.texts,
            canvasSize: doodle.meta.canvasSize,
            fitting: paperFrame.size,
            displayScale: displayScale,
            style: colorScheme == .dark ? .dark : .light
        )
        let target = CGRect(origin: CGPoint(x: 0, y: 2), size: RecentStrip.cardSize(for: doodle))
        flying = FlyingDoodle(id: doodle.id, image: image, frame: paperFrame, corner: 26)
        Task {
            await Task.yield()
            withAnimation(.spring(duration: 0.7, bounce: 0.15)) {
                flying?.frame = target
                flying?.corner = 12
            }
            try? await Task.sleep(for: .milliseconds(700))
            if flying?.id == doodle.id { flying = nil }
            showCheck(doodle.id)
        }
    }

    private func showCheck(_ id: UUID) {
        withAnimation(.spring(duration: 0.3)) { checkedID = id }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if checkedID == id {
                withAnimation(.easeOut(duration: 0.3)) { checkedID = nil }
            }
        }
    }

    /// 自分の絵への、相手の返事（要件 F-5）。
    private var replies: [UUID: [ReactionKind]] {
        guard group.kind != .solo else { return [:] }
        var result: [UUID: [ReactionKind]] = [:]
        for doodle in history.items where doodle.meta.isMine(me: app.me) {
            let kinds = app.partnerReactions(to: doodle)
            if !kinds.isEmpty { result[doodle.id] = kinds }
        }
        return result
    }

    /// 取り消そうとしている絵が、ふたりの絵か（相手の画面からも消える）。
    private var removingShared: Bool {
        guard let removing else { return false }
        return app.cloudGroup(id: removing.meta.groupID) != nil
    }

    /// いま開いていない宛先に、まだ開いていない絵があるか。
    private var newElsewhere: Bool {
        !history.groupsWithNew.subtracting([app.selectedGroupID]).isEmpty
    }

    /// 押した通知の一枚を開く。綴りにまだ入っていなければ、取りに行ったあとで（cloudDidChange）もう一度探す。
    private func openPendingNotification() {
        guard let url = NotificationRouter.pending else { return }
        if let doodle = Self.doodle(for: url) {
            _ = NotificationRouter.take()
            replaying = doodle
        }
    }

    /// ウィジェットから開いた URL の一枚。inkling://doodle/<ID> はその一枚、inkling://latest はいまの一枚（前の版のウィジェット）。
    static func doodle(for url: URL, store: HistoryStore? = .standard, now: Date = .now) -> StoredDoodle? {
        guard url.scheme == "inkling" else { return nil }
        if url.host == "doodle", let id = UUID(uuidString: url.lastPathComponent) {
            if let stored = store?.load(id) { return stored }
            // 綴りにまだ入っていない（アプリが取りに行く前）なら、ウィジェットの写しから探す。
            return [SharedStore.loadUpcoming(), SharedStore.loadLatest()]
                .compactMap { $0 }
                .first { $0.id == id && !$0.meta.isWaiting(at: now) }
        }
        if url.host == "latest" { return SharedStore.doodle(at: now) }
        return nil
    }

    /// 時刻を決めて送る道（要件 F-21）。相手とつながっているときだけ。
    private var schedule: InkToolbar.Schedule? {
        guard let morning = app.partnerMorning() else { return nil }
        return InkToolbar.Schedule(
            morning: morning,
            partnerTimeZone: app.partnerTimeZone(),
            onMorning: { post(deliverAt: app.partnerMorning() ?? morning) },
            onPickTime: { pickingTime = true }
        )
    }

    /// 案内を押したとき。ウィジェットと朝の手紙は説明を出し、招待は招待の画面を開く。
    private func openGuide(_ step: GuideStep) {
        switch step {
        case .widget:
            // 置くまで出し続ける（置いたら、アプリに戻ったときに消える）。
            guide = step
        case .invite:
            showingPairing = true
        case .morning:
            guide = step
            app.markGuideSeen(.morning)
        }
    }

    /// deliverAt は、時刻を決めて送るときの届ける時刻（要件 F-21）。ひとり使いでは使わない。
    private func post(deliverAt: Date? = nil) {
        let group = group
        let cloudGroup = app.currentCloudGroup
        // ふたりの一枚には、相手に渡した名前を載せる（空にしていても「自分」とは送らない）。
        let name = group.kind == .solo ? "自分" : app.senderName
        guard let doodle = model.post(
            canvasSize: paperSize,
            group: group,
            from: name,
            fromID: cloudGroup == nil ? nil : app.me,
            deliverAt: cloudGroup == nil ? nil : deliverAt,
            deliver: { doodle in try history.add(doodle) }
        ) else { return }
        app.refreshWidget()
        history.refreshLatest()
        if cloudGroup != nil {
            // 待たずにすぐ iCloud に送る（要件 R-5）。
            Task { await CloudSync.shared.send(doodle) }
            // 時刻を決めて送れた人には、朝の手紙の案内はもう要らない。
            if deliverAt != nil { app.markGuideSeen(.morning) }
        }
        postCount += 1
        fly(doodle)
        UIAccessibility.post(notification: .announcement, argument: "送りました")
    }

    /// 送れなかった一枚を、もう一度送る（要件 R-5）。
    private func retry(_ doodle: StoredDoodle) {
        history.clearFailed(doodle.id)
        Task { await CloudSync.shared.send(doodle) }
    }

    /// 取り消し（要件 F-8）。ふたりの一枚なら、相手の綴りとウィジェットからも消える。
    private func remove(_ doodle: StoredDoodle) {
        guard history.remove(doodle) else { return }
        if app.cloudGroup(id: doodle.meta.groupID) != nil {
            Task { await CloudSync.shared.delete(doodle) }
        }
        app.refreshWidget()
        history.refreshLatest()
    }

    /// 縦横の比 aspect の長方形を、available の中に一番大きく収める。
    static func fit(_ aspect: CGFloat, in available: CGSize) -> CGSize {
        guard available.width > 0, available.height > 0 else { return .zero }
        let width = min(available.width, available.height * aspect)
        return CGSize(width: width.rounded(.down), height: (width / aspect).rounded(.down))
    }
}

/// PKCanvasView を SwiftUI に置く。道具の切り替えは CanvasModel が直接 canvas に入れる。
struct PaperCanvas: UIViewRepresentable {
    let canvas: PKCanvasView

    func makeUIView(context: Context) -> PKCanvasView { canvas }
    func updateUIView(_ uiView: PKCanvasView, context: Context) {}
}

#Preview {
    CanvasScreen()
        .environment(AppModel())
}
