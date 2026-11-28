import UIKit

/// 描く紙の形。相手が置いたウィジェットの大きさに合わせる（要件 D-2）。
/// 縦横の比は、6.3 インチの iPhone のウィジェットの寸法（小 170×170、中 364×170、大 364×382 ポイント）から取った。
enum PaperShape: String, Codable, CaseIterable, Identifiable, Sendable {
    case small
    case medium
    case large

    var id: String { rawValue }

    /// 幅 ÷ 高さ。
    var aspectRatio: CGFloat {
        switch self {
        case .small: 1
        case .medium: 364.0 / 170.0
        case .large: 364.0 / 382.0
        }
    }

    var label: String {
        switch self {
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        }
    }

    /// 縦横の比。ウィジェットが測った実際の寸法があればそれを使い、なければ目安の比を使う（要件 D-2）。
    func aspectRatio(measured sizes: [PaperShape: WidgetSizeRecord]) -> CGFloat {
        sizes[self]?.aspectRatio ?? aspectRatio
    }
}

/// インクの5色（要件 F-2）。
/// PencilKit には明るい表示のときの色を渡す。暗い表示では PencilKit が明るさを入れ替えて描く（墨は白っぽくなる）。
enum InkColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case sumi
    case ai
    case shu
    case moegi
    case kohaku

    var id: String { rawValue }

    var name: String {
        switch self {
        case .sumi: "墨"
        case .ai: "藍"
        case .shu: "朱"
        case .moegi: "萌黄"
        case .kohaku: "琥珀"
        }
    }

    /// PencilKit に渡す色（明るい表示のときの色）。
    var inkColor: UIColor {
        switch self {
        case .sumi: UIColor(hex: 0x222226)
        case .ai: UIColor(hex: 0x2B4C7E)
        case .shu: UIColor(hex: 0xC8452F)
        case .moegi: UIColor(hex: 0x5E8B2E)
        case .kohaku: UIColor(hex: 0xC98A12)
        }
    }

    /// 色を選ぶ丸に使う色。暗い表示では、紙の上で実際に見える色に寄せる。
    var swatchColor: UIColor {
        UIColor { traits in
            guard traits.userInterfaceStyle == .dark else { return inkColor }
            switch self {
            case .sumi: return UIColor(hex: 0xECECEF)
            case .ai: return UIColor(hex: 0x93AEE0)
            case .shu: return UIColor(hex: 0xF08A74)
            case .moegi: return UIColor(hex: 0xA6CF78)
            case .kohaku: return UIColor(hex: 0xF0C062)
            }
        }
    }
}

/// ペンの太さの3段（要件 F-2）。
enum InkWidth: Int, Codable, CaseIterable, Sendable {
    case thin
    case regular
    case bold

    var points: CGFloat {
        switch self {
        case .thin: 3
        case .regular: 6
        case .bold: 11
        }
    }

    var label: String {
        switch self {
        case .thin: "細"
        case .regular: "中"
        case .bold: "太"
        }
    }

    var next: InkWidth {
        InkWidth(rawValue: (rawValue + 1) % InkWidth.allCases.count) ?? .regular
    }
}

/// 墨と紙の色（要件 D-1）。暗い表示では紙と墨が入れ替わる。
enum Palette {
    /// 描く紙と、ウィジェットの地。
    static let paper = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x26262B) : UIColor(hex: 0xFAFAF8) }
    /// 画面の地（紙の外側）。
    static let ground = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x1A1A1D) : UIColor(hex: 0xEEF0F3) }
    /// 添え書き（送り主と時刻）の文字。
    static let note = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x9EA1AB) : UIColor(hex: 0x636773) }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
