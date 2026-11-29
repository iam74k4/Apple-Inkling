import PencilKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 届いた一枚。開くとすぐ描いた順の再生が始まり、もう一度も見られる（要件 F-6・F-17）。
struct ReplayScreen: View {
    let doodle: StoredDoodle
    @State private var run = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 共有のシートに見せる小さな絵。開いたときに一度だけ作る。
    @State private var thumbnail: Image?

    var body: some View {
        NavigationStack {
            // 紙とボタンを画面の真ん中に寄せる（下の半分が空かないように）。
            VStack(spacing: 20) {
                Spacer(minLength: 0)
                ReplayCanvas(doodle: doodle, run: run, animated: !reduceMotion)
                    .aspectRatio(doodle.meta.canvasSize.width / max(doodle.meta.canvasSize.height, 1), contentMode: .fit)
                    .background(Color(uiColor: Palette.paper))
                    .clipShape(.rect(cornerRadius: 30, style: .continuous))
                    .shadow(color: .black.opacity(0.10), radius: 18, y: 8)
                    .accessibilityElement()
                    .accessibilityLabel(doodle.meta.accessibilityText(relativeTo: .now))

                // ボタンは記号だけ（名前は VoiceOver で読める）。
                HStack(spacing: 16) {
                    Button {
                        run += 1
                    } label: {
                        Image(systemName: "play.fill")
                            .frame(width: 28, height: 28)
                    }
                    .accessibilityLabel("もう一度見る")
                    // 画像で保存（写真に保存・共有）は無料（要件 F-11）。大きな画像は、押して共有するときに作る。
                    ShareLink(
                        item: DoodlePhoto(doodle: doodle),
                        preview: SharePreview("\(doodle.meta.from) からの絵", image: thumbnail ?? Image(systemName: "scribble"))
                    ) {
                        Image(systemName: "square.and.arrow.down")
                            .frame(width: 28, height: 28)
                    }
                    .accessibilityLabel("画像で保存")
                }
                .font(.title3)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.extraLarge)

                Spacer(minLength: 0)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: Palette.ground).ignoresSafeArea())
            .task {
                guard thumbnail == nil else { return }
                let image = DrawingRenderer.photo(of: doodle.drawing, texts: doodle.meta.texts, canvasSize: doodle.meta.canvasSize, scale: 1)
                thumbnail = Image(uiImage: image)
            }
            // 題名は時刻だけ。ふたりの絵（送り主の ID がある絵）は送り主の名前も添える。
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }
}

private extension ReplayScreen {
    var title: String {
        let time = NoteTime.string(for: doodle.meta.sentAt, relativeTo: .now)
        return doodle.meta.fromID == nil ? time : "\(doodle.meta.from) ・ \(time)"
    }
}

/// 写真に保存する一枚。共有するときに、紙の色を敷いた PNG を作る（要件 F-11）。
struct DoodlePhoto: Transferable {
    let doodle: StoredDoodle

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { photo in
            let image = DrawingRenderer.photo(
                of: photo.doodle.drawing,
                texts: photo.doodle.meta.texts,
                canvasSize: photo.doodle.meta.canvasSize
            )
            guard let data = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
            return data
        }
    }
}

/// 再生を描く面。
struct ReplayCanvas: UIViewRepresentable {
    let doodle: StoredDoodle
    let run: Int
    let animated: Bool

    func makeUIView(context: Context) -> ReplayView {
        let view = ReplayView(canvasSize: doodle.meta.canvasSize)
        view.play(doodle, animated: animated)
        context.coordinator.lastRun = run
        return view
    }

    func updateUIView(_ uiView: ReplayView, context: Context) {
        guard context.coordinator.lastRun != run else { return }
        context.coordinator.lastRun = run
        uiView.play(doodle, animated: animated)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var lastRun = 0
    }
}

/// 描いたときの紙の大きさのまま線（PKCanvasView）と文字を重ね、面の大きさに合わせて縮める。
final class ReplayView: UIView {
    private let paper = UIView()
    private let canvas = PKCanvasView()
    private let textView = ReplayTextView()
    private let canvasSize: CGSize
    private var timeline: ReplayTimeline?
    private var link: CADisplayLink?
    private var startedAt: CFTimeInterval = 0
    /// いま canvas に入れてある線の、見えている点の数。変わったときだけ線を組み直す。
    private var shownPointCount = -1

    init(canvasSize: CGSize) {
        self.canvasSize = canvasSize
        super.init(frame: .zero)
        canvas.isUserInteractionEnabled = false
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.contentInsetAdjustmentBehavior = .never
        textView.canvasSize = canvasSize
        paper.bounds = CGRect(origin: .zero, size: canvasSize)
        canvas.frame = paper.bounds
        textView.frame = paper.bounds
        paper.addSubview(canvas)
        paper.addSubview(textView)
        addSubview(paper)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = min(bounds.width / max(canvasSize.width, 1), bounds.height / max(canvasSize.height, 1))
        paper.transform = CGAffineTransform(scaleX: scale, y: scale)
        paper.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    func play(_ doodle: StoredDoodle, animated: Bool) {
        link?.invalidate()
        link = nil
        textView.texts = doodle.meta.texts
        guard animated else {
            canvas.drawing = doodle.drawing
            textView.visibleCounts = nil
            return
        }
        let timeline = ReplayTimeline(drawing: doodle.drawing, texts: doodle.meta.texts)
        self.timeline = timeline
        canvas.drawing = PKDrawing()
        shownPointCount = 0
        textView.visibleCounts = timeline.visibleCharacters(at: 0)
        startedAt = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() {
        guard let timeline else { return }
        let elapsed = CACurrentMediaTime() - startedAt
        let pointCount = timeline.visiblePointCount(at: elapsed)
        if pointCount != shownPointCount {
            shownPointCount = pointCount
            canvas.drawing = timeline.drawing(at: elapsed)
        }
        textView.visibleCounts = timeline.visibleCharacters(at: elapsed)
        if elapsed >= timeline.duration {
            canvas.drawing = timeline.drawing(at: timeline.duration)
            textView.visibleCounts = nil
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

/// 置いた文字を描く層。visibleCounts が nil なら全部、あれば文字ごとにその字数まで描く。
final class ReplayTextView: UIView {
    var canvasSize: CGSize = .zero
    var texts: [TextItem] = [] { didSet { setNeedsDisplay() } }
    var visibleCounts: [UUID: Int]? { didSet { if visibleCounts != oldValue { setNeedsDisplay() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
        // 明暗が変わったら、文字の色を描き直す。
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ReplayTextView, _: UITraitCollection) in
            view.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ rect: CGRect) {
        for item in texts {
            let count = visibleCounts.map { $0[item.id] ?? 0 }
            if count == 0 { continue }
            // swatchColor はいまの明暗で色が決まる（暗い表示では紙の上で見える明るい色）。
            DrawingRenderer.draw(item, canvasSize: canvasSize, color: item.color.swatchColor, visibleCount: count)
        }
    }
}
