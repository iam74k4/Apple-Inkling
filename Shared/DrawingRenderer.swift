import PencilKit
import UIKit

/// 一枚（線のデータと置いた文字）を、置く場所に合わせて絵にする（要件 T-11・F-17）。
enum DrawingRenderer {
    enum Style: Sendable {
        /// 明るい表示。描いたときの色のまま。
        case light
        /// 暗い表示。PencilKit が明るさを入れ替える（墨は白っぽくなる）。文字も同じ色に寄せる。
        case dark
        /// ロック画面・着色したホーム画面。白一色で、線を太らせる。
        case mono
    }

    /// 描いたときの紙（canvasSize）を、target の中に収まる大きさで描き出す。背景は透明。
    static func image(
        of drawing: PKDrawing,
        texts: [TextItem] = [],
        canvasSize: CGSize,
        fitting target: CGSize,
        displayScale: CGFloat,
        style: Style
    ) -> UIImage {
        let rect = CGRect(origin: .zero, size: canvasSize)
        let fit = min(target.width / max(canvasSize.width, 1), target.height / max(canvasSize.height, 1))
        let scale = max(1, displayScale * fit)

        let source: PKDrawing
        let traits: UITraitCollection
        switch style {
        case .light:
            source = drawing
            traits = UITraitCollection(userInterfaceStyle: .light)
        case .dark:
            source = drawing
            traits = UITraitCollection(userInterfaceStyle: .dark)
        case .mono:
            // 明るい表示として描けば、白はそのまま白で出る（暗い表示だと PencilKit が黒に入れ替える）。
            source = monochrome(drawing, widthFactor: 1.8)
            traits = UITraitCollection(userInterfaceStyle: .light)
        }

        var lines = UIImage()
        traits.performAsCurrent {
            lines = source.image(from: rect, scale: scale)
        }
        guard !texts.isEmpty else { return lines }

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: canvasSize, format: format).image { _ in
            lines.draw(in: rect)
            for item in texts {
                draw(item, canvasSize: canvasSize, color: textColor(item.color, style: style))
            }
        }
    }

    /// 写真に保存する一枚（要件 F-11）。紙の色を地に敷き、明るい表示の色で描く。
    static func photo(of drawing: PKDrawing, texts: [TextItem], canvasSize: CGSize, scale: CGFloat = 3) -> UIImage {
        let content = image(of: drawing, texts: texts, canvasSize: canvasSize, fitting: canvasSize, displayScale: scale, style: .light)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let paper = Palette.paper.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        return UIGraphicsImageRenderer(size: canvasSize, format: format).image { context in
            paper.setFill()
            context.fill(CGRect(origin: .zero, size: canvasSize))
            content.draw(in: CGRect(origin: .zero, size: canvasSize))
        }
    }

    /// 文字を、真ん中の位置に合わせて描く。紙からはみ出さないように枠の中へ寄せる。
    /// visibleCount を渡すと、その字数までを描く（再生で一字ずつ出すため）。
    /// まだ出さない字も透明にして並べるので、字が増えても文字の位置は動かない。
    static func draw(_ item: TextItem, canvasSize: CGSize, color: UIColor, visibleCount: Int? = nil) {
        let text = NSMutableAttributedString(string: item.text, attributes: textAttributes(item.size, color: color))
        if let visibleCount, visibleCount < item.text.count {
            let start = item.text.index(item.text.startIndex, offsetBy: max(visibleCount, 0))
            let hidden = NSRange(start..<item.text.endIndex, in: item.text)
            text.addAttribute(.foregroundColor, value: UIColor.clear, range: hidden)
        }
        text.draw(with: textFrame(item, canvasSize: canvasSize), options: [.usesLineFragmentOrigin], context: nil)
    }

    /// 文字が占める大きさ（紙の幅の 9 割で折り返す）。
    static func textSize(_ item: TextItem, canvasSize: CGSize) -> CGSize {
        let maxWidth = canvasSize.width * TextFont.maxWidthRatio
        let bounds = NSAttributedString(string: item.text, attributes: textAttributes(item.size, color: .black))
            .boundingRect(with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], context: nil)
        return CGSize(width: ceil(bounds.width), height: ceil(bounds.height))
    }

    /// 文字が占める枠（紙の座標）。紙からはみ出す分は、枠ごと内側へ寄せる。
    static func textFrame(_ item: TextItem, canvasSize: CGSize) -> CGRect {
        let size = textSize(item, canvasSize: canvasSize)
        var origin = CGPoint(x: item.centerX - size.width / 2, y: item.centerY - size.height / 2)
        origin.x = min(max(origin.x, 0), max(canvasSize.width - size.width, 0))
        origin.y = min(max(origin.y, 0), max(canvasSize.height - size.height, 0))
        return CGRect(origin: origin, size: size)
    }

    static func textAttributes(_ size: TextSize, color: UIColor) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        return [.font: TextFont.uiFont(size), .foregroundColor: color, .paragraphStyle: paragraph]
    }

    static func textColor(_ ink: InkColor, style: Style) -> UIColor {
        switch style {
        case .light: ink.inkColor
        case .dark: ink.swatchColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        case .mono: .white
        }
    }

    /// すべての線を白にし、太さを widthFactor 倍にする。
    static func monochrome(_ drawing: PKDrawing, widthFactor: CGFloat) -> PKDrawing {
        let strokes = drawing.strokes.map { stroke -> PKStroke in
            let points = stroke.path.map { point in
                PKStrokePoint(
                    location: point.location,
                    timeOffset: point.timeOffset,
                    size: CGSize(width: point.size.width * widthFactor, height: point.size.height * widthFactor),
                    opacity: point.opacity,
                    force: point.force,
                    azimuth: point.azimuth,
                    altitude: point.altitude
                )
            }
            let path = PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate)
            return PKStroke(ink: PKInk(stroke.ink.inkType, color: .white), path: path, transform: stroke.transform, mask: stroke.mask)
        }
        return PKDrawing(strokes: strokes)
    }
}
