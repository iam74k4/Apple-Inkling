import Foundation

/// 初めての人への案内の1つ（要件 F-22）。
/// 画面の文字は出さないのが基本（要件 D-8）だが、ここだけは短い言葉で出す。済んだら出さない。
enum GuideStep: String, CaseIterable, Identifiable, Sendable {
    /// ウィジェットを置く。置くまで出す（置かないと、このアプリの絵はどこにも出ないため）。
    case widget
    /// 相手を招待する。つながるか、招待の画面を一度開くまで出す（ひとりで使う人に出し続けないように）。
    case invite
    /// 朝に届ける（要件 F-21）。つながった後、一度読むか、時刻を決めて送るまで出す。
    case morning

    var id: String { rawValue }

    /// 描く画面に出す短い言葉。
    var title: String {
        switch self {
        case .widget: "ウィジェットを置く"
        case .invite: "相手を招待"
        case .morning: "朝に届ける"
        }
    }

    var symbol: String {
        switch self {
        case .widget: "widget.small.badge.plus"
        case .invite: "person.2.badge.plus"
        case .morning: "sunrise"
        }
    }

    /// VoiceOver で読む、押すと起きること。
    var hint: String {
        switch self {
        case .widget: "押すと、ウィジェットの置き方を見られます"
        case .invite: "押すと、相手を招待する画面を開きます"
        case .morning: "押すと、朝に届ける送り方を見られます"
        }
    }
}

enum FirstRunGuide {
    /// いま出す案内。多くても2つ（招待と朝は、つながる前と後で入れ替わる）。
    /// widgetPlaced は、この端末にウィジェットが置かれているか。まだ聞いていなければ nil（出さない。聞いた後に消えるちらつきを避ける）。
    static func pending(widgetPlaced: Bool?, paired: Bool, seen: Set<GuideStep>) -> [GuideStep] {
        var steps: [GuideStep] = []
        if widgetPlaced == false { steps.append(.widget) }
        if paired {
            if !seen.contains(.morning) { steps.append(.morning) }
        } else if !seen.contains(.invite) {
            steps.append(.invite)
        }
        return steps
    }

    private static let seenKey = "seenGuides"

    static func loadSeen(from defaults: UserDefaults = .standard) -> Set<GuideStep> {
        Set((defaults.stringArray(forKey: seenKey) ?? []).compactMap(GuideStep.init(rawValue:)))
    }

    static func saveSeen(_ seen: Set<GuideStep>, to defaults: UserDefaults = .standard) {
        defaults.set(seen.map(\.rawValue).sorted(), forKey: seenKey)
    }
}
