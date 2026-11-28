#!/usr/bin/env swift
// アプリのアイコンを描いて書き出す。紙の上に、墨で一筆書きのハートと、朱の小さな印。
//
//   swift scripts/make-app-icon.swift Inkling/Assets.xcassets/AppIcon.appiconset
//
// 明るい・暗い・着色（ホーム画面を着色したとき）の3枚を、1024×1024 で書く。色は Shared/PaperAndInk.swift と同じ。

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct IconStyle {
    let file: String
    let background: (CGFloat, CGFloat, CGFloat)
    let ink: (CGFloat, CGFloat, CGFloat)
    let seal: (CGFloat, CGFloat, CGFloat)
}

func rgb(_ hex: UInt32) -> (CGFloat, CGFloat, CGFloat) {
    (CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255)
}

let styles = [
    IconStyle(file: "AppIcon.png", background: rgb(0xFAFAF8), ink: rgb(0x222226), seal: rgb(0xC8452F)),
    IconStyle(file: "AppIcon-Dark.png", background: rgb(0x1E1E22), ink: rgb(0xECECEF), seal: rgb(0xF08A74)),
    IconStyle(file: "AppIcon-Tinted.png", background: rgb(0x000000), ink: rgb(0xFFFFFF), seal: rgb(0xB8B8B8)),
]

// 一筆書きのハート。上のくぼみから左へ回って下の先へ、右へ回って上へ戻り、少しはねて終わる（1024 の座標。y は下向き）。
typealias Segment = (CGPoint, CGPoint, CGPoint, CGPoint)
let segments: [Segment] = [
    (CGPoint(x: 512, y: 392), CGPoint(x: 468, y: 262), CGPoint(x: 268, y: 250), CGPoint(x: 268, y: 440)),
    (CGPoint(x: 268, y: 440), CGPoint(x: 272, y: 592), CGPoint(x: 432, y: 690), CGPoint(x: 512, y: 772)),
    (CGPoint(x: 512, y: 772), CGPoint(x: 592, y: 690), CGPoint(x: 752, y: 592), CGPoint(x: 756, y: 440)),
    (CGPoint(x: 756, y: 440), CGPoint(x: 760, y: 252), CGPoint(x: 560, y: 260), CGPoint(x: 526, y: 384)),
    (CGPoint(x: 526, y: 384), CGPoint(x: 518, y: 412), CGPoint(x: 522, y: 432), CGPoint(x: 540, y: 446)),
]

func point(_ s: Segment, _ t: CGFloat) -> CGPoint {
    let u = 1 - t
    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
    return CGPoint(x: a * s.0.x + b * s.1.x + c * s.2.x + d * s.3.x,
                   y: a * s.0.y + b * s.1.y + c * s.2.y + d * s.3.y)
}

/// 筆の太さ。入りは太く、終わりに向けて細くなる。曲がり目で少し太る。
func radius(_ progress: CGFloat) -> CGFloat {
    let base = 30 - 18 * progress
    let swell = 5 * sin(progress * .pi * 4)
    let entry = progress < 0.04 ? (progress / 0.04) : 1
    return max(4, (base + swell) * (0.55 + 0.45 * entry))
}

func draw(_ style: IconStyle, to url: URL) throws {
    let size = 1024
    guard let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { throw NSError(domain: "icon", code: 1) }
    // y を下向きにする。
    context.translateBy(x: 0, y: CGFloat(size))
    context.scaleBy(x: 1, y: -1)

    context.setFillColor(red: style.background.0, green: style.background.1, blue: style.background.2, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: size, height: size))

    // 線は、細かく刻んだ点に丸い筆先を置いて描く。
    context.setFillColor(red: style.ink.0, green: style.ink.1, blue: style.ink.2, alpha: 1)
    let steps = 900
    let total = segments.count * steps
    for (index, segment) in segments.enumerated() {
        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let progress = (CGFloat(index * steps) + CGFloat(step)) / CGFloat(total)
            let p = point(segment, t)
            let r = radius(progress)
            context.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }
    }

    // 朱の印（右下の小さな角丸の四角）。
    context.setFillColor(red: style.seal.0, green: style.seal.1, blue: style.seal.2, alpha: 1)
    let seal = CGPath(roundedRect: CGRect(x: 690, y: 700, width: 92, height: 92), cornerWidth: 18, cornerHeight: 18, transform: nil)
    context.addPath(seal)
    context.fillPath()

    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw NSError(domain: "icon", code: 2) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw NSError(domain: "icon", code: 3) }
}

guard CommandLine.arguments.count > 1 else {
    FileHandle.standardError.write(Data("使い方: swift scripts/make-app-icon.swift <AppIcon.appiconset のパス>\n".utf8))
    exit(1)
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for style in styles {
    try draw(style, to: directory.appending(path: style.file))
    print("書いた: \(style.file)")
}
