import PencilKit
import UIKit

/// 線のデータ（PKDrawing）を、置く場所に合わせて絵にする（要件 T-11）。
enum DrawingRenderer {
    enum Style: Sendable {
        /// 明るい表示。描いたときの色のまま。
        case light
        /// 暗い表示。PencilKit が明るさを入れ替える（墨は白っぽくなる）。
        case dark
        /// ロック画面・着色したホーム画面。白一色で、線を太らせる。
        case mono
    }

    /// 描いたときの紙（canvasSize）を、target の中に収まる大きさで描き出す。背景は透明。
    static func image(
        of drawing: PKDrawing,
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

        var image = UIImage()
        traits.performAsCurrent {
            image = source.image(from: rect, scale: scale)
        }
        return image
    }

    /// 写真に保存する一枚（要件 F-11）。紙の色を地に敷き、明るい表示の色で描く。
    static func photo(of drawing: PKDrawing, canvasSize: CGSize, scale: CGFloat = 3) -> UIImage {
        let lines = image(of: drawing, canvasSize: canvasSize, fitting: canvasSize, displayScale: scale, style: .light)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let paper = Palette.paper.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        return UIGraphicsImageRenderer(size: canvasSize, format: format).image { context in
            paper.setFill()
            context.fill(CGRect(origin: .zero, size: canvasSize))
            lines.draw(in: CGRect(origin: .zero, size: canvasSize))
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
