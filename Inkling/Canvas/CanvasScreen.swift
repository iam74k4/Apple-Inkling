import PencilKit
import SwiftUI
import WidgetKit

/// 描く画面（最初の画面）。紙は相手のウィジェットの形にし、道具は下に浮く Liquid Glass の帯に置く。
struct CanvasScreen: View {
    @State private var model = CanvasModel()
    @State private var replaying: StoredDoodle?
    @State private var lastPosted: StoredDoodle?
    @State private var showingPostedNotice = false
    @State private var postCount = 0
    @State private var showingSettings = false
    @State private var paperSize: CGSize = .zero
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let size = Self.fit(model.paperAspect, in: proxy.size)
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
                    .clipShape(.rect(cornerRadius: 30, style: .continuous))
                    .shadow(color: .black.opacity(0.10), radius: 18, y: 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onAppear { paperSize = size }
                    .onChange(of: size) { _, newValue in paperSize = newValue }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("落書きの紙")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Color(uiColor: Palette.ground).ignoresSafeArea())
            .navigationTitle("自分へ")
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
            .alert(
                "投函できませんでした",
                isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.clearError() } })
            ) {
                Button("OK") { model.clearError() }
            } message: {
                Text(model.lastError ?? "")
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    // ウィジェットを置いたり大きさを変えたりした後に戻ってきたとき、紙の形を合わせ直す。
                    model.refreshMeasuredSizes()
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

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Picker("紙の形", selection: Binding(get: { model.shape }, set: { model.requestShape($0) })) {
                    ForEach(PaperShape.allCases) { shape in
                        Text("ウィジェット：\(shape.label)").tag(shape)
                    }
                }
            } label: {
                Label("紙の形", systemImage: "rectangle.ratio.16.to.9")
            }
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
        guard let doodle = model.post(canvasSize: paperSize) else { return }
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
