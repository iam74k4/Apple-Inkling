import Observation
import PencilKit
import WidgetKit

/// 描く画面の状態。PKCanvasView は1つだけ作り、ここで持つ。
@MainActor
@Observable
final class CanvasModel: NSObject, PKCanvasViewDelegate {
    @ObservationIgnored let canvas = PKCanvasView()

    var color: InkColor = .sumi { didSet { applyTool() } }
    var width: InkWidth = .regular { didSet { applyTool() } }
    var erasing = false { didSet { applyTool() } }
    /// 試作では自分で選ぶ。M2 から、相手が置いたウィジェットに合わせる（要件 D-2）。
    var shape: PaperShape = .medium { didSet { saveDraftSoon() } }
    /// ウィジェットが測った実際の寸法。M2 からは相手の Device から受け取る（要件 T-30）。
    private(set) var measuredSizes: [PaperShape: WidgetSizeRecord] = [:]
    private(set) var hasStrokes = false
    private(set) var lastError: String?
    @ObservationIgnored private var draftTask: Task<Void, Never>?

    /// 紙の縦横の比。
    var paperAspect: CGFloat { shape.aspectRatio(measured: measuredSizes) }

    override init() {
        super.init()
        canvas.delegate = self
        canvas.drawingPolicy = .anyInput
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.contentInsetAdjustmentBehavior = .never
        applyTool()
        restoreDraft()
        refreshMeasuredSizes()
    }

    func refreshMeasuredSizes() {
        measuredSizes = SharedStore.widgetSizes()
    }

    func select(_ ink: InkColor) {
        color = ink
        erasing = false
    }

    func cycleWidth() {
        width = width.next
        erasing = false
    }

    /// 最後に引いた1本を消す。
    func undo() {
        var drawing = canvas.drawing
        guard !drawing.strokes.isEmpty else { return }
        drawing.strokes.removeLast()
        canvas.drawing = drawing
    }

    func clear() {
        canvas.drawing = PKDrawing()
    }

    /// 投函。App Group に置き、ウィジェットを描き直させる。紙は白に戻し、描きかけも消す。
    func post(canvasSize: CGSize) -> StoredDoodle? {
        let doodle = StoredDoodle(
            drawing: canvas.drawing,
            meta: DoodleMeta(
                id: UUID(),
                from: "自分",
                sentAt: .now,
                shape: shape,
                canvasWidth: canvasSize.width,
                canvasHeight: canvasSize.height
            )
        )
        do {
            try SharedStore.saveLatest(doodle)
            lastError = nil
        } catch {
            lastError = "保存できませんでした（App Group を開けません）"
            return nil
        }
        WidgetCenter.shared.reloadAllTimelines()
        clear()
        draftTask?.cancel()
        DraftStore.clear()
        return doodle
    }

    /// アプリが裏に回るときに、待たずに描きかけを書く。
    func saveDraftNow() {
        draftTask?.cancel()
        writeDraft()
    }

    nonisolated func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        MainActor.assumeIsolated {
            hasStrokes = !canvasView.drawing.strokes.isEmpty
            saveDraftSoon()
        }
    }

    // MARK: 描きかけ（要件 F-12）

    private func restoreDraft() {
        guard let draft = DraftStore.load(), let drawing = try? PKDrawing(data: draft.drawing) else { return }
        shape = draft.shape
        canvas.drawing = drawing
        hasStrokes = !drawing.strokes.isEmpty
    }

    /// 描くたびに書くと重いので、手が止まってから書く。
    private func saveDraftSoon() {
        draftTask?.cancel()
        draftTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.writeDraft()
        }
    }

    private func writeDraft() {
        let drawing = canvas.drawing
        if drawing.strokes.isEmpty {
            DraftStore.clear()
        } else {
            DraftStore.save(Draft(drawing: drawing.dataRepresentation(), shape: shape))
        }
    }

    private func applyTool() {
        canvas.tool = erasing
            ? PKEraserTool(.vector)
            : PKInkingTool(.pen, color: color.inkColor, width: width.points)
    }
}
