import UIKit

/// 紙の上に置いた文字（要件 F-15・T-33）。線のデータ（PKDrawing）とは別に持つ。
struct TextItem: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var text: String
    /// 文字の真ん中の位置。描いたときの紙の座標（ポイント）。
    var centerX: Double
    var centerY: Double
    var size: TextSize
    var color: InkColor
    /// 置いた時刻。「ひとつ戻す」で線と比べて新しいほうを消すのと、再生の順番に使う。
    var createdAt: Date

    var center: CGPoint {
        get { CGPoint(x: centerX, y: centerY) }
        set {
            centerX = newValue.x
            centerY = newValue.y
        }
    }

    /// 文字の枠が紙からはみ出ない位置に、真ん中を寄せる。
    static func clampedCenter(_ center: CGPoint, for item: TextItem, in paperSize: CGSize) -> CGPoint {
        var probe = item
        probe.center = center
        let size = DrawingRenderer.textSize(probe, canvasSize: paperSize)
        func clamp(_ value: CGFloat, half: CGFloat, limit: CGFloat) -> CGFloat {
            guard limit > half * 2 else { return limit / 2 }
            return min(max(value, half), limit - half)
        }
        return CGPoint(
            x: clamp(center.x, half: size.width / 2, limit: paperSize.width),
            y: clamp(center.y, half: size.height / 2, limit: paperSize.height)
        )
    }

    /// 1つに打てる字数（仮。要件 T-33）。
    static let maxLength = 60
    /// 1枚に置ける数（仮。要件 T-33）。
    static let maxCount = 10
}

/// 文字の大きさの3段。紙の座標でのポイント。
enum TextSize: String, Codable, CaseIterable, Identifiable, Sendable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var points: CGFloat {
        switch self {
        case .small: 18
        case .medium: 28
        case .large: 44
        }
    }

    var label: String {
        switch self {
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        }
    }

    /// 大きさの切り替えに出す記号。
    var symbol: String {
        switch self {
        case .small: "textformat.size.smaller"
        case .medium: "textformat.size"
        case .large: "textformat.size.larger"
        }
    }

    /// 知らない値は、中として読む。
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = TextSize(rawValue: raw) ?? .medium
    }
}

/// 文字の書体。手書きに近い丸い書体にする（要件 F-15）。
enum TextFont {
    static let name = "HiraMaruProN-W4"

    static func uiFont(_ size: TextSize) -> UIFont {
        UIFont(name: name, size: size.points) ?? .systemFont(ofSize: size.points, weight: .medium)
    }

    /// 1行に収める幅の上限（紙の幅に対する割合）。これを超えると折り返す。
    static let maxWidthRatio: CGFloat = 0.9
}
