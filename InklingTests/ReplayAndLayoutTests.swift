import Foundation
import PencilKit
import Testing
@testable import Inkling

/// 描いた順の再生（要件 F-6・F-17・T-5）と、文字の枠・紙の形（要件 D-2・F-15）。
struct ReplayTimelineTests {
    /// created に引き始め、duration 秒かけて引いた、点が count 個の線。
    private func stroke(created: Date, duration: TimeInterval, count: Int = 11) -> PKStroke {
        let points = (0..<count).map { index in
            let t = duration * Double(index) / Double(count - 1)
            return PKStrokePoint(location: CGPoint(x: Double(index) * 5, y: 10), timeOffset: t,
                                 size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: created))
    }

    private let start = Date(timeIntervalSince1970: 1_000_000)

    @Test func 線と線の間の待ちは詰める() {
        // 1秒の線を引き、5秒休んで、もう1本1秒。待ちは 0.25 秒に詰まり、全体は 2.25 秒。
        let drawing = PKDrawing(strokes: [
            stroke(created: start, duration: 1),
            stroke(created: start.addingTimeInterval(6), duration: 1),
        ])
        let timeline = ReplayTimeline(drawing: drawing)
        #expect(abs(timeline.strokesDuration - 2.25) < 0.001)
        #expect(timeline.drawing(at: 1.1).strokes.count == 1)
        #expect(timeline.drawing(at: 2.25).strokes.count == 2)
    }

    @Test func 長い一枚は3秒に縮める() {
        let drawing = PKDrawing(strokes: [stroke(created: start, duration: 12)])
        let timeline = ReplayTimeline(drawing: drawing)
        #expect(abs(timeline.strokesDuration - 3) < 0.001)
        #expect(timeline.visiblePointCount(at: 3) == 11)
        #expect(timeline.visiblePointCount(at: 1.5) < 11)
    }

    @Test func 文字は線のあとに一字ずつ出る() {
        let text = TextItem(text: "またね", centerX: 0, centerY: 0, size: .medium, color: .sumi, createdAt: start)
        let timeline = ReplayTimeline(drawing: PKDrawing(strokes: [stroke(created: start, duration: 1)]), texts: [text])
        #expect(timeline.visibleCharacters(at: 0.5)[text.id] == 0)
        #expect(timeline.visibleCharacters(at: 1.15 + 0.01)[text.id] == 1)
        #expect(timeline.visibleCharacters(at: timeline.duration)[text.id] == 3)
    }

    @Test func 文字が多くても全部で3秒ほどに収める() {
        let texts = (0..<10).map { index in
            TextItem(text: String(repeating: "あ", count: 60), centerX: 0, centerY: 0, size: .small, color: .sumi,
                     createdAt: start.addingTimeInterval(Double(index)))
        }
        let timeline = ReplayTimeline(drawing: PKDrawing(), texts: texts)
        #expect(timeline.duration <= ReplayTimeline.maxTextDuration + 0.001)
        #expect(texts.allSatisfy { timeline.visibleCharacters(at: timeline.duration)[$0.id] == 60 })
    }
}

struct LayoutTests {
    @Test func 文字の枠は紙からはみ出さない() {
        let paper = CGSize(width: 300, height: 120)
        let item = TextItem(text: "またね", centerX: 299, centerY: 119, size: .large, color: .sumi, createdAt: .now)
        let frame = DrawingRenderer.textFrame(item, canvasSize: paper)
        #expect(frame.maxX <= paper.width + 0.5)
        #expect(frame.maxY <= paper.height + 0.5)
        #expect(frame.minX >= 0)
    }

    @Test func 文字の真ん中は枠の半分だけ内側で止まる() {
        let paper = CGSize(width: 300, height: 120)
        let item = TextItem(text: "またね", centerX: 150, centerY: 60, size: .large, color: .sumi, createdAt: .now)
        let size = DrawingRenderer.textSize(item, canvasSize: paper)
        let clamped = TextItem.clampedCenter(CGPoint(x: 1000, y: -50), for: item, in: paper)
        #expect(abs(clamped.x - (paper.width - size.width / 2)) < 0.5)
        #expect(abs(clamped.y - size.height / 2) < 0.5)
    }

    @Test func 紙の形はウィジェットの絵の枠に合わせる() {
        // 中のウィジェット 364×170 の絵の枠は、余白 14 と添え書き 14 を除いた 336×128。
        let content = WidgetLayout.contentSize(for: CGSize(width: 364, height: 170), accessory: false)
        #expect(content == CGSize(width: 336, height: 128))
        #expect(abs(PaperShape.medium.aspectRatio - 336.0 / 128.0) < 0.001)
        let measured: [PaperShape: WidgetSizeRecord] = [.medium: WidgetSizeRecord(width: 321, height: 122)]
        #expect(abs(PaperShape.medium.aspectRatio(measured: measured) - 321.0 / 122.0) < 0.001)
    }

    @Test func 一番大きいウィジェットの形を選ぶ() {
        let sizes: [PaperShape: WidgetSizeRecord] = [.small: .init(width: 1, height: 1), .medium: .init(width: 2, height: 1)]
        #expect(PaperShape.largestMeasured(in: sizes) == .medium)
        #expect(PaperShape.largestMeasured(in: [:]) == nil)
    }
}
