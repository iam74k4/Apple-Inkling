import PencilKit
import SwiftUI
import WidgetKit

/// 描く画面（最初の画面）。
/// 上から、綴り（新しい順の一枚）→ 紙（相手のウィジェットの形）→ ウィジェットの形の切り替え → 道具の帯（Liquid Glass）。
/// 上のバーの真ん中には宛先（グループ）を出す（要件 G-5。試作はひとり使いだけ）。
struct CanvasScreen: View {
    @State private var model = CanvasModel()
    @State private var history = HistoryModel()
    @State private var replaying: StoredDoodle?
    @State private var removing: StoredDoodle?
    @State private var lastPosted: StoredDoodle?
    @State private var showingPostedNotice = false
    @State private var postCount = 0
    @State private var showingSettings = false
    @State private var paperSize: CGSize = .zero
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let group = DoodleGroup.solo

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                RecentStrip(history: history, onOpen: { replaying = $0 }, onRemove: { removing = $0 })
                paper
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 8)
            .background(Color(uiColor: Palette.ground).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) {
                InkToolbar(model: model, onText: { model.beginNewText(paperSize: paperSize) }, onPost: post)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            .overlay(alignment: .top) { postedNotice }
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
            .confirmationDialog(
                "紙の形を変えますか？",
                isPresented: Binding(get: { model.pendingShape != nil }, set: { if !$0 { model.pendingShape = nil } }),
                titleVisibility: .visible
            ) {
                Button("変える") { model.confirmShapeChange() }
                Button("やめる", role: .cancel) { model.pendingShape = nil }
            } message: {
                Text("紙からはみ出した線は、相手に送られません。")
            }
            .confirmationDialog(
                "この一枚を取り消しますか？",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                titleVisibility: .visible,
                presenting: removing
            ) { doodle in
                Button("取り消す", role: .destructive) { history.remove(doodle) }
                Button("やめる", role: .cancel) {}
            } message: { _ in
                Text(group.kind == .solo
                     ? "綴りとウィジェットから消えます。"
                     : "相手の綴りとウィジェットからも消えます。相手がもう見ているかもしれません。")
            }
            .alert(
                "投函できませんでした",
                isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.clearError() } })
            ) {
                Button("OK") { model.clearError() }
            } message: {
                Text(model.lastError ?? "")
            }
            .alert(
                "うまくいきませんでした",
                isPresented: Binding(get: { history.lastError != nil }, set: { if !$0 { history.clearError() } })
            ) {
                Button("OK") { history.clearError() }
            } message: {
                Text(history.lastError ?? "")
            }
            // ウィジェットを押したときは、その一枚を描いた順に見せる（要件 F-20）。
            .onOpenURL { url in
                guard url.scheme == "inkling", url.host == "latest", let latest = SharedStore.loadLatest() else { return }
                replaying = latest
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    // ウィジェットを置いたり大きさを変えたりした後に戻ってきたとき、紙の形を合わせ直す。
                    model.refreshMeasuredSizes()
                    history.reload()
                    // アプリを開いたときにも、ウィジェットを描き直させる（要件 T-12）。
                    WidgetCenter.shared.reloadAllTimelines()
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
            let rowHeight: CGFloat = 44
            let size = Self.fit(model.paperAspect, in: CGSize(width: proxy.size.width, height: max(proxy.size.height - rowHeight - 12, 0)))
            VStack(spacing: 12) {
                PaperCanvas(canvas: model.canvas)
                    .frame(width: size.width, height: size.height)
                    .overlay {
                        if !model.hasContent {
                            Text("ここに指で描く")
                                .font(.callout)
                                .foregroundStyle(Color(uiColor: Palette.note))
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        TextLayer(model: model, paperSize: size)
                    }
                    .background(Color(uiColor: Palette.paper))
                    .clipShape(.rect(cornerRadius: 26, style: .continuous))
                    .shadow(color: .black.opacity(0.10), radius: 18, y: 8)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("落書きの紙")
                shapeRow
                    .frame(width: max(size.width, 240), height: rowHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { paperSize = size }
            .onChange(of: size) { _, newValue in paperSize = newValue }
        }
    }

    /// ウィジェットの形の切り替え。紙のすぐ下に置き、いまの形がひと目で分かるようにする（要件 D-2）。
    private var shapeRow: some View {
        HStack(spacing: 12) {
            Label(group.kind == .solo ? "自分のウィジェットの形" : "相手のウィジェットの形", systemImage: "rectangle.on.rectangle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Picker("ウィジェットの形", selection: Binding(get: { model.shape }, set: { model.requestShape($0) })) {
                ForEach(PaperShape.allCases) { shape in
                    Text(shape.label).tag(shape)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 160)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    // MARK: 上のバー

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 0) {
                Text("\(group.name)へ")
                    .font(.headline)
                Text(group.kind.label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("宛先：\(group.name)、\(group.kind.label)")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("ひとつ戻す", systemImage: "arrow.uturn.backward", action: model.undo)
                .disabled(!model.canUndo)
            Button("設定", systemImage: "gearshape") {
                showingSettings = true
            }
        }
    }

    /// 投函の後に、上から少しだけ出す知らせ。「見る」で、投函した一枚を描いた順に見られる。
    @ViewBuilder
    private var postedNotice: some View {
        if showingPostedNotice, let lastPosted {
            HStack(spacing: 12) {
                Label("投函しました", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                Button("見る") {
                    showingPostedNotice = false
                    replaying = lastPosted
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .padding(.top, 8)
            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .combine)
        }
    }

    private func post() {
        guard let doodle = model.post(canvasSize: paperSize, group: group) else { return }
        history.add(doodle)
        lastPosted = doodle
        postCount += 1
        withAnimation { showingPostedNotice = true }
        UIAccessibility.post(notification: .announcement, argument: "投函しました")
        let count = postCount
        Task {
            try? await Task.sleep(for: .seconds(4))
            if count == postCount {
                withAnimation { showingPostedNotice = false }
            }
        }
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
}
