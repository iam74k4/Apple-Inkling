import PencilKit
import SwiftUI

/// 描く画面（最初の画面）。紙は相手のウィジェットの形にし、道具は下に浮く Liquid Glass の帯に置く。
struct CanvasScreen: View {
    @State private var model = CanvasModel()
    @State private var replaying: StoredDoodle?
    @State private var showingTools = false
    @State private var paperSize: CGSize = .zero
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let size = Self.fit(model.paperAspect, in: proxy.size)
                PaperCanvas(canvas: model.canvas)
                    .frame(width: size.width, height: size.height)
                    .background(Color(uiColor: Palette.paper))
                    .clipShape(.rect(cornerRadius: 30, style: .continuous))
                    .shadow(color: .black.opacity(0.10), radius: 18, y: 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onAppear { paperSize = size }
                    .onChange(of: size) { _, newValue in paperSize = newValue }
                    .accessibilityLabel("落書きの紙")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Color(uiColor: Palette.ground).ignoresSafeArea())
            .navigationTitle("自分へ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) {
                InkToolbar(model: model, onPost: post)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            .sheet(item: $replaying) { doodle in
                ReplayScreen(doodle: doodle)
            }
            .sheet(isPresented: $showingTools) {
                PrototypeToolsScreen()
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    // ウィジェットを置いたり大きさを変えたりした後に戻ってきたとき、紙の形を合わせ直す。
                    model.refreshMeasuredSizes()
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
                Picker("紙の形", selection: $model.shape) {
                    ForEach(PaperShape.allCases) { shape in
                        let measured = model.measuredSizes[shape] != nil ? "（測った寸法）" : ""
                        Text("相手のウィジェット：\(shape.label)\(measured)").tag(shape)
                    }
                }
            } label: {
                Label("紙の形", systemImage: "rectangle.ratio.16.to.9")
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("ひとつ戻す", systemImage: "arrow.uturn.backward", action: model.undo)
                .disabled(!model.hasStrokes)
            Button("試作の道具", systemImage: "wrench.and.screwdriver") {
                showingTools = true
            }
        }
    }

    private func post() {
        guard let doodle = model.post(canvasSize: paperSize) else { return }
        replaying = doodle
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
