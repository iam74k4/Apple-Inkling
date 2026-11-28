import PencilKit

/// 描いた順の再生（要件 F-6・T-5）。線の点ごとの時刻から、ある時刻までに引かれていた線を組み立てる。
/// 線と線の間の待ちは maxGap に詰め、全体は maxDuration に縮める。
struct ReplayTimeline {
    private struct Item {
        let stroke: PKStroke
        let points: [PKStrokePoint]
        /// 点ごとの再生の時刻（秒）。
        let times: [TimeInterval]
    }

    private let items: [Item]
    let duration: TimeInterval

    init(drawing: PKDrawing, maxDuration: TimeInterval = 3, maxGap: TimeInterval = 0.25) {
        let strokes = drawing.strokes.sorted { $0.path.creationDate < $1.path.creationDate }
        var built: [(PKStroke, [PKStrokePoint], [TimeInterval])] = []
        var clock: TimeInterval = 0
        var previousEnd: Date?

        for stroke in strokes {
            let points = Array(stroke.path)
            guard !points.isEmpty else { continue }
            let created = stroke.path.creationDate
            let gap = previousEnd.map { min(maxGap, max(0.05, created.timeIntervalSince($0))) } ?? 0
            let start = clock + gap
            let times = points.map { start + $0.timeOffset }
            let length = points.last?.timeOffset ?? 0
            clock = start + length
            previousEnd = created.addingTimeInterval(length)
            built.append((stroke, points, times))
        }

        let factor = clock > maxDuration ? maxDuration / clock : 1
        items = built.map { Item(stroke: $0.0, points: $0.1, times: $0.2.map { $0 * factor }) }
        duration = clock * factor
    }

    /// 時刻 t（秒）までに引かれていた線。
    func drawing(at t: TimeInterval) -> PKDrawing {
        var strokes: [PKStroke] = []
        for item in items {
            guard let first = item.times.first, t >= first else { break }
            if let last = item.times.last, t >= last {
                strokes.append(item.stroke)
            } else {
                let count = item.times.prefix { $0 <= t }.count
                let path = PKStrokePath(
                    controlPoints: Array(item.points.prefix(max(count, 1))),
                    creationDate: item.stroke.path.creationDate
                )
                strokes.append(PKStroke(ink: item.stroke.ink, path: path, transform: item.stroke.transform, mask: item.stroke.mask))
            }
        }
        return PKDrawing(strokes: strokes)
    }
}
