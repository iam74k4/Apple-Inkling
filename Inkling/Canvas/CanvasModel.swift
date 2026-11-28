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
    private(set) var shape: PaperShape = .small
    /// 描いた後に紙の形を変えようとしたときの、確かめを待っている形。
    var pendingShape: PaperShape?
    /// 紙の上に置いた文字（要件 F-15）。
    private(set) var texts: [TextItem] = []
    /// 打ち始めた文字。シートを出すために使う。
    var editingText: TextItem?
    /// シートで打っている途中の文字。描きかけ（F-12）に含めるために、シートから写してもらう。
    @ObservationIgnored var editingDraft: TextItem?
    /// 文字を打つときの大きさ（最後に選んだもの）。
    var textSize: TextSize = .medium
    /// ウィジェットが測った、絵が入る枠の寸法。M2 からは相手の Device から受け取る（要件 T-30）。
    private(set) var measuredSizes: [PaperShape: WidgetSizeRecord] = [:]
    private(set) var hasStrokes = false
    private(set) var canUndo = false
    private(set) var lastError: String?
    @ObservationIgnored private var draftTask: Task<Void, Never>?

    // MARK: 取り消し
    /// 線と文字をまとめた、ある時点の紙。「ひとつ戻す」はこれを1つ前に戻す。
    private struct Snapshot {
        var drawing: PKDrawing
        var texts: [TextItem]
    }
    @ObservationIgnored private var history: [Snapshot] = []
    /// いま canvas に入っている線。PencilKit からの変更の知らせが、利用者の操作か、こちらで入れたものかを見分ける。
    @ObservationIgnored private var lastDrawing = PKDrawing()
    private static let historyLimit = 50

    /// 紙の縦横の比。
    var paperAspect: CGFloat { shape.aspectRatio(measured: measuredSizes) }
    /// 投函できるか。文字だけの一枚も送れる（要件 F-16）。
    var hasContent: Bool { hasStrokes || !texts.isEmpty }
    var canAddText: Bool { texts.count < TextItem.maxCount }

    override init() {
        super.init()
        canvas.delegate = self
        canvas.drawingPolicy = .anyInput
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.contentInsetAdjustmentBehavior = .never
        applyTool()
        refreshMeasuredSizes()
        shape = PaperShape.largestMeasured(in: measuredSizes) ?? .small
        restoreDraft()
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

    func clearError() {
        lastError = nil
    }

    // MARK: 紙の形

    /// 紙の形を変える。描いた後なら、はみ出るかもしれないので確かめを出す。
    func requestShape(_ newShape: PaperShape) {
        guard newShape != shape else { return }
        if hasContent {
            pendingShape = newShape
        } else {
            shape = newShape
            saveDraftSoon()
        }
    }

    func confirmShapeChange() {
        guard let pendingShape else { return }
        shape = pendingShape
        self.pendingShape = nil
        saveDraftSoon()
    }

    // MARK: 取り消し

    /// 1つ前の紙に戻す。線を引く・消しゴム・文字を置く・直す・動かす・消す、のどれでも戻せる。
    func undo() {
        guard let snapshot = history.popLast() else { return }
        lastDrawing = snapshot.drawing
        canvas.drawing = snapshot.drawing
        texts = snapshot.texts
        hasStrokes = !snapshot.drawing.strokes.isEmpty
        canUndo = !history.isEmpty
        saveDraftSoon()
    }

    private func recordForUndo(drawing: PKDrawing? = nil) {
        history.append(Snapshot(drawing: drawing ?? canvas.drawing, texts: texts))
        if history.count > Self.historyLimit { history.removeFirst() }
        canUndo = true
    }

    private func resetPaper() {
        lastDrawing = PKDrawing()
        canvas.drawing = PKDrawing()
        texts = []
        history = []
        canUndo = false
        hasStrokes = false
    }

    // MARK: 文字（要件 F-15）

    /// 新しい文字を打ち始める。置き場所は紙の真ん中（置いた後に指で動かせる）。
    func beginNewText(paperSize: CGSize) {
        guard canAddText else { return }
        editingText = TextItem(
            text: "",
            centerX: paperSize.width / 2,
            centerY: paperSize.height / 2,
            size: textSize,
            color: color,
            createdAt: .now
        )
    }

    func beginEditing(_ item: TextItem) {
        editingText = item
    }

    /// 打ち終えた文字を置く。空なら置かない（直していた文字なら消す）。
    func commitText(_ edited: TextItem) {
        editingText = nil
        editingDraft = nil
        var item = edited
        item.text = String(item.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(TextItem.maxLength))
        textSize = item.size
        let existing = texts.firstIndex { $0.id == item.id }
        if let existing, texts[existing] == item { return }
        if item.text.isEmpty && existing == nil { return }
        recordForUndo()
        if item.text.isEmpty {
            texts.removeAll { $0.id == item.id }
        } else if let existing {
            texts[existing] = item
        } else if canAddText {
            texts.append(item)
        }
        saveDraftSoon()
    }

    func deleteText(_ id: TextItem.ID) {
        editingText = nil
        editingDraft = nil
        guard texts.contains(where: { $0.id == id }) else { return }
        recordForUndo()
        texts.removeAll { $0.id == id }
        saveDraftSoon()
    }

    func cancelEditing() {
        editingText = nil
        editingDraft = nil
    }

    /// 文字を動かし始める。戻すときは、動かす前の位置に戻る。
    func beginMoving() {
        recordForUndo()
    }

    /// 文字の真ん中を動かす。文字の枠が紙からはみ出ない所で止める。
    func move(_ id: TextItem.ID, to center: CGPoint, within paperSize: CGSize) {
        guard let index = texts.firstIndex(where: { $0.id == id }) else { return }
        texts[index].center = TextItem.clampedCenter(center, for: texts[index], in: paperSize)
    }

    func finishMoving() {
        saveDraftSoon()
    }

    // MARK: 投函

    /// 投函。App Group に置き、ウィジェットを描き直させる。紙は白に戻し、描きかけも消す。
    func post(canvasSize: CGSize, group: DoodleGroup) -> StoredDoodle? {
        let paper = CGRect(origin: .zero, size: canvasSize)
        // 紙の外にしかない線は送らない（紙の形を変えた後に、見えないまま届くのを防ぐ）。
        var drawing = canvas.drawing
        drawing.strokes.removeAll { !$0.renderBounds.intersects(paper) }
        let placed = texts.map { item in
            var item = item
            item.center = TextItem.clampedCenter(item.center, for: item, in: canvasSize)
            return item
        }
        let doodle = StoredDoodle(
            drawing: drawing,
            meta: DoodleMeta(
                id: UUID(),
                from: "自分",
                sentAt: .now,
                shape: shape,
                canvasWidth: canvasSize.width,
                canvasHeight: canvasSize.height,
                texts: placed,
                groupID: group.id
            )
        )
        do {
            try SharedStore.saveLatest(doodle)
            lastError = nil
        } catch {
            lastError = "保存できませんでした。もう一度投函してください。"
            return nil
        }
        WidgetCenter.shared.reloadAllTimelines()
        resetPaper()
        // 次の一枚は、ペンから始める。
        erasing = false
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
            let drawing = canvasView.drawing
            // こちらで入れた線（戻す・白に戻す・描きかけの読み込み）なら、取り消しの記録は足さない。
            if drawing != lastDrawing {
                recordForUndo(drawing: lastDrawing)
                lastDrawing = drawing
            }
            hasStrokes = !drawing.strokes.isEmpty
            saveDraftSoon()
        }
    }

    // MARK: 描きかけ（要件 F-12）

    private func restoreDraft() {
        guard let draft = DraftStore.load(), let drawing = try? PKDrawing(data: draft.drawing) else { return }
        shape = draft.shape
        lastDrawing = drawing
        canvas.drawing = drawing
        texts = draft.texts ?? []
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
        var draftTexts = texts
        // シートで打っている途中の文字も残す（打っている間にアプリが終わっても消えないように）。
        if let editing = editingDraft, !editing.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let index = draftTexts.firstIndex(where: { $0.id == editing.id }) {
                draftTexts[index] = editing
            } else {
                draftTexts.append(editing)
            }
        }
        if drawing.strokes.isEmpty && draftTexts.isEmpty {
            DraftStore.clear()
        } else {
            DraftStore.save(Draft(drawing: drawing.dataRepresentation(), shape: shape, texts: draftTexts))
        }
    }

    private func applyTool() {
        // 消しゴムは、触れた所だけを消す（線を丸ごと消すと、思ったより多く消えるため）。
        canvas.tool = erasing
            ? PKEraserTool(.bitmap)
            : PKInkingTool(.pen, color: color.inkColor, width: width.points)
    }
}
