import PencilKit
import SwiftUI
import UIKit

/// 届いた一枚。開くとすぐ描いた順の再生が始まり、もう一度も見られる（要件 F-6）。
struct ReplayScreen: View {
    let doodle: StoredDoodle
    @State private var run = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var photo: Image {
        Image(uiImage: DrawingRenderer.photo(of: doodle.drawing, canvasSize: doodle.meta.canvasSize))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                ReplayCanvas(
                    drawing: doodle.drawing,
                    canvasSize: doodle.meta.canvasSize,
                    run: run,
                    animated: !reduceMotion
                )
                .aspectRatio(doodle.meta.canvasSize.width / max(doodle.meta.canvasSize.height, 1), contentMode: .fit)
                .background(Color(uiColor: Palette.paper))
                .clipShape(.rect(cornerRadius: 30, style: .continuous))
                .shadow(color: .black.opacity(0.10), radius: 18, y: 8)
                .accessibilityLabel("\(doodle.meta.from) からの落書き、\(doodle.meta.sentAt.formatted(date: .omitted, time: .shortened))")

                Text("\(doodle.meta.from) ・ \(doodle.meta.sentAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.footnote)
                    .foregroundStyle(Color(uiColor: Palette.note))

                HStack(spacing: 12) {
                    Button("描いた順に見る", systemImage: "play.fill") {
                        run += 1
                    }
                    .buttonStyle(.glass)

                    // 画像で保存（写真に保存・共有）は無料（要件 F-11）。
                    ShareLink(
                        item: photo,
                        preview: SharePreview("\(doodle.meta.from) からの落書き", image: photo)
                    ) {
                        Label("画像で保存", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.glass)
                }
                .controlSize(.large)

                Spacer(minLength: 0)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: Palette.ground).ignoresSafeArea())
            .navigationTitle("投函しました")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }
}

/// 再生を描く面。PKCanvasView を描いたときの大きさのまま置き、面の大きさに合わせて縮める。
struct ReplayCanvas: UIViewRepresentable {
    let drawing: PKDrawing
    let canvasSize: CGSize
    let run: Int
    let animated: Bool

    func makeUIView(context: Context) -> ReplayView {
        let view = ReplayView(canvasSize: canvasSize)
        view.play(drawing, animated: animated)
        context.coordinator.lastRun = run
        return view
    }

    func updateUIView(_ uiView: ReplayView, context: Context) {
        guard context.coordinator.lastRun != run else { return }
        context.coordinator.lastRun = run
        uiView.play(drawing, animated: animated)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var lastRun = 0
    }
}

final class ReplayView: UIView {
    private let canvas = PKCanvasView()
    private let canvasSize: CGSize
    private var timeline: ReplayTimeline?
    private var link: CADisplayLink?
    private var startedAt: CFTimeInterval = 0

    init(canvasSize: CGSize) {
        self.canvasSize = canvasSize
        super.init(frame: .zero)
        canvas.isUserInteractionEnabled = false
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.frame = CGRect(origin: .zero, size: canvasSize)
        addSubview(canvas)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = min(bounds.width / max(canvasSize.width, 1), bounds.height / max(canvasSize.height, 1))
        canvas.transform = .identity
        canvas.frame = CGRect(origin: .zero, size: canvasSize)
        canvas.transform = CGAffineTransform(scaleX: scale, y: scale)
        canvas.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    func play(_ drawing: PKDrawing, animated: Bool) {
        link?.invalidate()
        link = nil
        guard animated else {
            canvas.drawing = drawing
            return
        }
        timeline = ReplayTimeline(drawing: drawing)
        canvas.drawing = PKDrawing()
        startedAt = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() {
        guard let timeline else { return }
        let elapsed = CACurrentMediaTime() - startedAt
        canvas.drawing = timeline.drawing(at: elapsed)
        if elapsed >= timeline.duration {
            link?.invalidate()
            link = nil
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            link?.invalidate()
            link = nil
        }
    }
}
