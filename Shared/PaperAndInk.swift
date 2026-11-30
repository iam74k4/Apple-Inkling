import UIKit

/// 描く紙の形。相手が置いたウィジェットの大きさに合わせる（要件 D-2）。
enum PaperShape: String, Codable, CaseIterable, Identifiable, Sendable {
    case small
    case medium
    case large

    var id: String { rawValue }

    /// 幅 ÷ 高さ。ウィジェットがまだ寸法を測っていないときの目安。
    /// 6.3 インチの iPhone のウィジェット（小 170×170、中 364×170、大 364×382 ポイント）から、
    /// 余白と添え書きを除いた「絵が入る枠」の比にしてある（WidgetLayout）。
    var aspectRatio: CGFloat {
        let size: CGSize = switch self {
        case .small: CGSize(width: 170, height: 170)
        case .medium: CGSize(width: 364, height: 170)
        case .large: CGSize(width: 364, height: 382)
        }
        let content = WidgetLayout.contentSize(for: size, accessory: false)
        return content.width / max(content.height, 1)
    }

    var label: String {
        switch self {
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        }
    }

    /// 紙の形の切り替えに出す記号（ウィジェットの形の SF Symbols）。
    var symbol: String {
        switch self {
        case .small: "widget.small"
        case .medium: "widget.medium"
        case .large: "widget.large"
        }
    }

    /// 縦横の比。ウィジェットが測った実際の寸法があればそれを使い、なければ目安の比を使う（要件 D-2）。
    func aspectRatio(measured sizes: [WidgetPlacement: WidgetSizeRecord]) -> CGFloat {
        sizes[WidgetPlacement(self)]?.aspectRatio ?? aspectRatio
    }

    /// 宛先の人が置いているウィジェットから、紙の形を選ぶ（要件 D-2）。
    /// ホーム画面に置いた形を先に（大 → 中 → 小。大きいほど目に入るため）。
    /// ロック画面にだけ置いている人には「中」（ロック画面の長方形と縦横の比がほぼ同じ）。何も置いていなければ nil。
    static func preferred(for placements: some Sequence<WidgetPlacement>) -> PaperShape? {
        let placed = Set(placements)
        if let home = [PaperShape.large, .medium, .small].first(where: { placed.contains(WidgetPlacement($0)) }) {
            return home
        }
        return placed.contains(.lockScreen) ? .medium : nil
    }

    /// 知らない値（新しい版で足した形など）は、小として読む。一枚がまるごと読めなくなるのを防ぐ。
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PaperShape(rawValue: raw) ?? .small
    }
}

/// ウィジェットの置き場所（要件 D-2・T-30）。ホーム画面の小・中・大と、ロック画面の長方形。
/// 紙の形（PaperShape）はホーム画面の3つだけ。ロック画面には、どの形の一枚も縮めて収める。
enum WidgetPlacement: String, Codable, CaseIterable, Identifiable, Sendable {
    case small
    case medium
    case large
    case lockScreen

    var id: String { rawValue }

    init(_ shape: PaperShape) {
        switch shape {
        case .small: self = .small
        case .medium: self = .medium
        case .large: self = .large
        }
    }

    /// ホーム画面の置き場所なら、その紙の形。
    var paperShape: PaperShape? {
        switch self {
        case .small: .small
        case .medium: .medium
        case .large: .large
        case .lockScreen: nil
        }
    }

    var isLockScreen: Bool { self == .lockScreen }

    /// 外寸の目安（6.3 インチの iPhone。ロック画面の長方形は機種で少し違う）。測る前の見本に使う。
    var nominalSize: CGSize {
        switch self {
        case .small: CGSize(width: 170, height: 170)
        case .medium: CGSize(width: 364, height: 170)
        case .large: CGSize(width: 364, height: 382)
        case .lockScreen: CGSize(width: 160, height: 72)
        }
    }

    /// 絵が入る枠の目安。
    var nominalContentSize: CGSize {
        WidgetLayout.contentSize(for: nominalSize, accessory: isLockScreen)
    }

    /// 絵が入る枠の寸法から、ウィジェットの外寸に戻す（見本の形を本物に合わせる）。
    func outerSize(forContent content: CGSize) -> CGSize {
        if isLockScreen {
            return CGSize(
                width: content.width + WidgetLayout.accessoryInset * 2,
                height: content.height + WidgetLayout.accessoryInset * 2 + WidgetLayout.accessoryFooter
            )
        }
        return CGSize(width: content.width + WidgetLayout.inset * 2, height: content.height + WidgetLayout.inset * 2 + WidgetLayout.footer)
    }

    var label: String {
        switch self {
        case .small: "ホーム画面の小"
        case .medium: "ホーム画面の中"
        case .large: "ホーム画面の大"
        case .lockScreen: "ロック画面"
        }
    }
}

/// ウィジェットの中の並べ方。アプリ（紙の形）とウィジェット（絵を描く枠）で同じ値を使う。
enum WidgetLayout {
    /// 絵のまわりの余白。
    static let inset: CGFloat = 14
    /// 下の添え書き（送り主と時刻）の高さ。
    static let footer: CGFloat = 14
    /// ロック画面の長方形の余白。
    static let accessoryInset: CGFloat = 2
    /// ロック画面の長方形の、下の添え書き（送り主と時刻）の高さ（要件 D-4）。
    static let accessoryFooter: CGFloat = 12

    /// ウィジェットの寸法から、絵が入る枠の寸法を出す。
    static func contentSize(for displaySize: CGSize, accessory: Bool) -> CGSize {
        if accessory {
            return CGSize(
                width: max(displaySize.width - accessoryInset * 2, 1),
                height: max(displaySize.height - accessoryInset * 2 - accessoryFooter, 1)
            )
        }
        return CGSize(
            width: max(displaySize.width - inset * 2, 1),
            height: max(displaySize.height - inset * 2 - footer, 1)
        )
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

    /// 知らない値（新しい版で足した色など）は、墨として読む。一枚がまるごと読めなくなるのを防ぐ。
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = InkColor(rawValue: raw) ?? .sumi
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
