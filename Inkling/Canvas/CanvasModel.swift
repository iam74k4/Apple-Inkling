import Observation
import PencilKit

/// 描く画面の状態。PKCanvasView は1つだけ作り、ここで持つ。
@MainActor
@Observable
final class CanvasModel: NSObject, PKCanvasViewDelegate {
    @ObservationIgnored let canvas = PKCanvasView()

    var color: InkColor = .sumi { didSet { applyTool() } }
    var width: InkWidth = .regular { didSet { applyTool() } }
    var erasing = false { didSet { applyTool() } }
    /// 宛先の人が置いたウィジェットの形に合わせる。送る人が変えることもできる（要件 D-2・G-6）。
    private(set) var shape: PaperShape = .small { didSet { revision += 1 } }
    /// 紙の上に置いた文字（要件 F-15）。
    private(set) var texts: [TextItem] = [] { didSet { revision += 1 } }
    /// 打ち始めた文字。シートを出すために使う。
    var editingText: TextItem?
    /// シートで打っている途中の文字。描きかけ（F-12）に含めるために、シートから写してもらう。
    @ObservationIgnored var editingDraft: TextItem?
    /// 文字を打つときの大きさ（最後に選んだもの）。
    var textSize: TextSize = .medium
    /// 宛先の人のウィジェットが測った、絵が入る枠の寸法。ひとり使いは自分のウィジェット、ふたりは相手の Device から（要件 T-30）。
    private(set) var measuredSizes: [WidgetPlacement: WidgetSizeRecord] = [:]
    /// 紙の中身（線・文字・形）が変わるたびに増える。相手の見え方の見本を描き直すために使う。
    private(set) var revision = 0
    private(set) var hasStrokes = false
    private(set) var canUndo = false
    private(set) var lastError: String?
    @ObservationIgnored private var draftTask: Task<Void, Never>?
    /// 見え方の見本の絵の作り置き。紙が変わるまで（revision が同じ間）は、描き直さずに使う。
    @ObservationIgnored private var previewCache: [String: UIImage] = [:]
    @ObservationIgnored private var previewCacheRevision = -1

    // MARK: 取り消し
    /// 線・文字・紙の形をまとめた、ある時点の紙。「ひとつ戻す」はこれを1つ前に戻す。
    private struct Snapshot {
        var drawing: PKDrawing
        var texts: [TextItem]
        var shape: PaperShape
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
        shape = PaperShape.preferred(for: measuredSizes.keys) ?? .small
        restoreDraft()
    }

    /// 見え方の見本の絵。画面を描き直すたびに全部の線を描き出さないように、紙が変わるまで覚えておく（要件 D-2）。
    func previewImage(key: String, make: () -> UIImage) -> UIImage {
        if previewCacheRevision != revision {
            previewCache = [:]
            previewCacheRevision = revision
        }
        if let cached = previewCache[key] { return cached }
        let image = make()
        previewCache[key] = image
        return image
    }

    func refreshMeasuredSizes() {
        measuredSizes = SharedStore.widgetSizes()
    }

    /// 宛先が変わったとき・相手の寸法が届いたときに、紙の形を宛先のウィジェットに合わせ直す。
    /// 描きかけがあるときは形を変えない（はみ出した線が消えないように）。
    func useRecipientSizes(_ sizes: [WidgetPlacement: WidgetSizeRecord]) {
        let changed = sizes != measuredSizes
        measuredSizes = sizes
        if changed, !hasContent, let preferred = PaperShape.preferred(for: sizes.keys) {
            shape = preferred
        }
        if changed { revision += 1 }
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

    /// 紙の形を変える。確かめは出さず、すぐ変える（描いた後でも「ひとつ戻す」で元の形に戻せる）。
    /// はみ出した線は紙の外に隠れ、送るときには入らない。
    func requestShape(_ newShape: PaperShape) {
        guard newShape != shape else { return }
        if hasContent { recordForUndo() }
        shape = newShape
        saveDraftSoon()
    }

    // MARK: 取り消し

    /// 1つ前の紙に戻す。線を引く・消しゴム・文字を置く・直す・動かす・消す・紙の形を変える、のどれでも戻せる。
    func undo() {
        guard let snapshot = history.popLast() else { return }
        lastDrawing = snapshot.drawing
        canvas.drawing = snapshot.drawing
        texts = snapshot.texts
        shape = snapshot.shape
        hasStrokes = !snapshot.drawing.strokes.isEmpty
        canUndo = !history.isEmpty
        saveDraftSoon()
    }

    private func recordForUndo(drawing: PKDrawing? = nil) {
        history.append(Snapshot(drawing: drawing ?? canvas.drawing, texts: texts, shape: shape))
        if history.count > Self.historyLimit { history.removeFirst() }
        canUndo = true
    }

    /// 紙を白に戻す。「ひとつ戻す」で元に戻せるので、確かめは出さない。
    func clearPaper() {
        guard hasContent else { return }
        recordForUndo()
        lastDrawing = PKDrawing()
        canvas.drawing = PKDrawing()
        texts = []
        hasStrokes = false
        saveDraftSoon()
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
    /// 紙の一枚をまとめて deliver に渡す（綴りに残す・iCloud に送る）。渡せたら紙を白に戻す。
    /// deliverAt は、時刻を決めて送るときの届ける時刻（要件 F-21）。すぐ送るときは nil。
    func post(canvasSize: CGSize, group: DoodleGroup, from: String, fromID: String?, deliverAt: Date? = nil, deliver: (StoredDoodle) throws -> Void) -> StoredDoodle? {
        let paper = CGRect(origin: .zero, size: canvasSize)
        // 紙の外にしかない線は送らない（紙の形を変えた後に、見えないまま届くのを防ぐ）。
        var drawing = canvas.drawing
        drawing.strokes.removeAll { !$0.renderBounds.intersects(paper) }
        // ふたりの一枚は iCloud の記録に入るので、大きさの上限を超えたら送らない（要件 T-4）。
        // 送ってから届かないより、紙に残したまま理由を出すほうが分かりやすい。
        if group.kind != .solo, !DoodleLimits.fits(drawingBytes: drawing.dataRepresentation().count) {
            lastError = "絵が大きすぎて送れません。線を少し減らしてください。"
            return nil
        }
        let placed = texts.map { item in
            var item = item
            item.center = TextItem.clampedCenter(item.center, for: item, in: canvasSize)
            return item
        }
        let doodle = StoredDoodle(
            drawing: drawing,
            meta: DoodleMeta(
                id: UUID(),
                from: from,
                fromID: fromID,
                sentAt: .now,
                shape: shape,
                canvasWidth: canvasSize.width,
                canvasHeight: canvasSize.height,
                texts: placed,
                groupID: group.id,
                deliverAt: deliverAt
            )
        )
        do {
            try deliver(doodle)
            lastError = nil
        } catch {
            lastError = "もう一度試してください。"
            return nil
        }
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
            revision += 1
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
