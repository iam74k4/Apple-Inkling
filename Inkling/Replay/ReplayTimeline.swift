import PencilKit

/// 描いた順の再生（要件 F-6・F-17・T-5）。
/// 線は点ごとの時刻から組み立て、線と線の間の待ちは maxGap に詰め、全体は maxDuration に縮める。
/// 線のあとに、置いた文字を置いた順に一字ずつ出す。
struct ReplayTimeline {
    private struct Item {
        let stroke: PKStroke
        let points: [PKStrokePoint]
        /// 点ごとの再生の時刻（秒）。
        let times: [TimeInterval]
    }

    private struct TextSchedule {
        let id: UUID
        let start: TimeInterval
        let length: Int
    }

    private let items: [Item]
    private let textSchedule: [TextSchedule]
    /// 線を引き終える時刻。
    let strokesDuration: TimeInterval
    /// 文字も出し終える時刻。
    let duration: TimeInterval

    /// 一字を出す間隔（字が多いときは、文字の全体が maxTextDuration に収まるように縮める）。
    static let characterInterval: TimeInterval = 0.07
    /// 文字を出し終えるまでの長さの上限（要件 T-5。長い文字でも再生が長くなりすぎないように）。
    static let maxTextDuration: TimeInterval = 3
    private let characterInterval: TimeInterval

    init(drawing: PKDrawing, texts: [TextItem] = [], maxDuration: TimeInterval = 3, maxGap: TimeInterval = 0.25) {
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
        strokesDuration = clock * factor

        // 文字は線のあと、置いた順に。全部の文字を出し終えるまでを maxTextDuration に収める。
        let ordered = texts.sorted(by: { $0.createdAt < $1.createdAt })
        let totalCharacters = ordered.reduce(0) { $0 + $1.text.count }
        let pauses = Double(max(ordered.count - 1, 0)) * 0.1
        let available = max(Self.maxTextDuration - pauses, 0.5)
        characterInterval = totalCharacters > 0 ? min(Self.characterInterval, available / Double(totalCharacters)) : Self.characterInterval
        var textClock = strokesDuration + (built.isEmpty ? 0 : 0.15)
        var schedule: [TextSchedule] = []
        for (index, text) in ordered.enumerated() {
            let length = text.text.count
            schedule.append(TextSchedule(id: text.id, start: textClock, length: length))
            textClock += Double(length) * characterInterval + (index < ordered.count - 1 ? 0.1 : 0)
        }
        textSchedule = schedule
        duration = max(strokesDuration, textClock)
    }

    /// 時刻 t（秒）までに見えている点の数。再生で、この数が変わったときだけ線を組み直すのに使う。
    func visiblePointCount(at t: TimeInterval) -> Int {
        var count = 0
        for item in items {
            guard let first = item.times.first, t >= first else { break }
            count += item.times.prefix { $0 <= t }.count
        }
        return count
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

    /// 時刻 t（秒）に、文字ごとに何字まで出ているか。
    func visibleCharacters(at t: TimeInterval) -> [UUID: Int] {
        var result: [UUID: Int] = [:]
        for entry in textSchedule {
            guard t >= entry.start, entry.length > 0 else {
                result[entry.id] = 0
                continue
            }
            let span = Double(entry.length) * characterInterval
            let progress = span > 0 ? min(1, (t - entry.start) / span) : 1
            result[entry.id] = max(1, Int((Double(entry.length) * progress).rounded(.up)))
        }
        return result
    }
}
